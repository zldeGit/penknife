using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;

namespace Toolbox
{
    /// "AI 助手"：在任何软件里选中文字，按某条指令的快捷键，回答显示在文字旁边的小窗口里。
    ///
    /// 接口地址、模型、密钥和指令清单存在共用的 AISettings.Shared 里（截图和剪贴板也要用），
    /// 这里只负责改它、存它，以及把指令的快捷键交给系统。
    public sealed class TextAITool : ITool
    {
        /// 一次最多发这么多字。不小心全选了一整篇长文档再按快捷键时拦下来，免得白花钱。
        private const int MaxCharacters = 30000;

        public string Id => "textAI";
        public string Title => "AI 助手";
        public string IconGlyph => Glyphs.Spark;
        public FrameworkElement CreatePage() => new TextAIPage(this).Root;
        public IEnumerable<object> TrayItems() => Enumerable.Empty<object>();

        /// 指令多了或少了，设置页要重建。
        public event Action ListChanged;
        /// 测试连接的状态变了，只需要更新那一小块。
        public event Action TestChanged;

        private static AISettings Settings => AISettings.Shared;
        private readonly Dictionary<string, HotKeyCenter.Registration> registrations = new Dictionary<string, HotKeyCenter.Registration>();
        /// 每条指令上一次开出来的小窗口，存的是"关掉它"这个动作。
        private readonly Dictionary<string, Action> closers = new Dictionary<string, Action>();
        private readonly DispatcherTimer saveTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(0.6) };
        private readonly CancellationTokenSource disposed = new CancellationTokenSource();
        private bool reading;

        // 取选中文字和开小窗口会动到用户的桌面，测试时换成假的。
        internal Func<Task<SelectedText.Selection>> ReadSelection = SelectedText.Read;
        internal Func<string, AIRequest, RECT?, IntPtr, Action> OpenPanel = (title, request, near, previous) =>
        {
            // 用户自己关掉的小窗口不该因为这里还记着就占着内存。
            // 选中的是 Penknife 自己小窗口里的回答时，没有"原文"可以替换。
            Native.GetWindowThreadProcessId(previous, out uint pid);
            var weak = new WeakReference<ResultPanel>(AIRunner.Run(title, request, near, allowReplace: pid != FrontWindow.OwnPid, previous: previous));
            return () => { if (weak.TryGetTarget(out var panel)) panel.Close(); };
        };

        public TextAITool()
        {
            saveTimer.Tick += (s, e) => SaveNow();
            RegisterAll();
        }

        public void Dispose()
        {
            disposed.Cancel();
            FlushSave();
            foreach (var r in registrations.Values) HotKeyCenter.Shared.Unregister(r);
            registrations.Clear();
        }

        // MARK: 指令清单

        /// "翻译"永远排最前，其余按添加的先后。
        public IEnumerable<AICommand> Commands => Settings.Commands.OrderBy(c => c.IsTranslate ? 0 : 1);

        public HotKeyCenter.Registration Registration(AICommand command) => registrations.TryGetValue(command.Id, out var r) ? r : null;

        public void SetName(AICommand command, string name)
        {
            // 截图和剪贴板那边按"翻译"这个名字显示它，不让改。
            if (command.IsTranslate) return;
            command.Name = name;
            ScheduleSave();
        }

        public void SetPrompt(AICommand command, string prompt)
        {
            command.Prompt = prompt;
            ScheduleSave();
        }

        public void SetCombo(AICommand command, ShortcutBindings combo)
        {
            command.Combo = combo;
            SaveNow();
            Register(command);
        }

        public void Add()
        {
            Settings.Commands.Add(new AICommand { Name = "新指令", Prompt = "" });
            SaveNow();
            ListChanged?.Invoke();
        }

        public void Delete(AICommand command)
        {
            if (command.IsTranslate) return;
            ShortcutRecorder.Shared.Stop();
            HotKeyCenter.Shared.Unregister(Registration(command));
            registrations.Remove(command.Id);
            CloseLast(command.Id);
            Settings.Commands.Remove(command);
            SaveNow();
            // 它占着的快捷键空出来了，之前因此没登记上的再试一次。
            RegisterAll();
            ListChanged?.Invoke();
        }

        /// 把被删掉的预置指令补回来，还留着的不动。按固定编号认，改过名字的也认得出。
        public void RestorePresets()
        {
            foreach (var preset in AICommand.Presets().Where(p => Settings.Commands.All(c => c.Id != p.Id)))
                Settings.Commands.Add(preset);
            SaveNow();
            ListChanged?.Invoke();
        }

        // MARK: 接口设置

        public string TestAnswer { get; private set; }
        public string TestError { get; private set; }
        /// 测试时顺带发现的情况，例如"这个模型不接受现在选的思考等级"。
        public string TestNote { get; private set; }
        public bool IsTesting { get; private set; }

        public void SetBaseUrl(string value) { Settings.BaseUrl = value; ClearTest(); ScheduleSave(); }
        public void SetModel(string value) { Settings.Model = value; ClearTest(); ScheduleSave(); }
        public void SetEffort(string value) { Settings.Effort = value; ClearTest(); SaveNow(); }

        /// 传空字符串表示清除。返回是否真的存进（或删掉）了。
        public bool SetKey(string key)
        {
            bool ok = Settings.SetKey(key);
            ClearTest();
            return ok;
        }

        /// 设置改了，之前的测试结果就不作数了。
        private void ClearTest()
        {
            if (TestAnswer == null && TestError == null) return;
            TestAnswer = TestError = TestNote = null;
            TestChanged?.Invoke();
        }

        /// 用当前填的地址、模型、密钥发一个很小的请求，看接口通不通。只在用户点按钮时才发。
        public async void TestConnection()
        {
            if (IsTesting) return;
            TestAnswer = TestError = TestNote = null;
            string url = Settings.BaseUrl, model = Settings.Model, effort = Settings.Effort, key = Settings.Key();
            if (!Settings.IsConfigured || key == null)
            {
                TestError = "接口地址、模型、密钥三样要先填齐。";
                TestChanged?.Invoke();
                return;
            }
            IsTesting = true;
            TestChanged?.Invoke();
            string answer = null, note = null, error = null;
            try
            {
                var response = await AIClient.Complete(new AIRequest { Prompt = "只回复两个字：正常" }, url, model, key, effort, disposed.Token);
                answer = response.Text;
                note = response.Note;
            }
            catch (OperationCanceledException) { return; }
            catch (Exception e) { error = e.Message; }
            IsTesting = false;
            // 等结果的时候设置又改过了，这个结果说的是旧设置，不显示。
            if (url == Settings.BaseUrl && model == Settings.Model && effort == Settings.Effort && key == Settings.Key())
            {
                TestAnswer = answer;
                TestNote = note;
                TestError = error;
            }
            TestChanged?.Invoke();
        }

        // MARK: 存盘

        /// 输入框里每敲一个字都会走到这里。等用户停手 0.6 秒再写文件。
        private void ScheduleSave()
        {
            saveTimer.Stop();
            saveTimer.Start();
        }

        private void SaveNow()
        {
            saveTimer.Stop();
            Settings.Save();
        }

        /// 还有没写进文件的改动就马上写。离开设置页和退出时调用。
        public void FlushSave()
        {
            if (saveTimer.IsEnabled) SaveNow();
        }

        // MARK: 选中文字后触发

        private void RegisterAll()
        {
            foreach (var command in Commands) Register(command);
        }

        private void Register(AICommand command)
        {
            var id = command.Id;
            registrations[id] = HotKeyCenter.Shared.Update(Registration(command), command.Combo, () => Trigger(id));
        }

        internal async void Trigger(string id)
        {
            var command = Settings.Commands.FirstOrDefault(c => c.Id == id);
            if (command == null) return;
            // 先看配置，没配好就不去取文字（取文字可能要替用户按一次复制，没必要白按）。
            if (!Settings.IsConfigured)
            {
                Toast.Show(AIException.NotConfigured, 5);
                return;
            }
            if (string.IsNullOrWhiteSpace(command.Prompt))
            {
                Toast.Show($"“{command.Name}”这条指令还没有写要求。", 3);
                return;
            }
            // 还在取选中文字时再按，不管是哪一条都忽略：两次复制叠在一起，剪贴板会恢复错。
            if (reading) return;
            reading = true;
            try
            {
                var front = Native.GetForegroundWindow();
                var selection = await ReadSelection();
                if (disposed.IsCancellationRequested) return;
                if (selection == null)
                {
                    if (FrontWindow.IsProtected(front)) Toast.Show("这个窗口以管理员身份运行，Penknife 取不到里面选中的文字。", 3);
                    else Toast.Show("没有选中文字");
                    return;
                }
                if (selection.Text.Length > MaxCharacters)
                {
                    Toast.Show($"选中的文字太长（{selection.Text.Length} 个字），请缩小范围后再试。", 4);
                    return;
                }
                // 先关掉这条指令上一次的小窗口（不管它答完没有）再开新的，不会越按越多。
                CloseLast(id);
                closers[id] = OpenPanel(command.Name, new AIRequest { Prompt = command.Prompt, Text = selection.Text }, selection.Bounds, front);
            }
            catch (Exception e)
            {
                Log.Info($"执行 AI 指令时出错：{e}");
                Toast.Show("取选中的文字时出错了，请再试一次。", 3);
            }
            finally { reading = false; }
        }

        private void CloseLast(string id)
        {
            if (!closers.TryGetValue(id, out var close)) return;
            closers.Remove(id);
            close();
        }
    }
}
