using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace Toolbox
{
    /// "AI 助手"的设置页：填接口、管指令清单、给指令录快捷键。
    /// 只有增删指令时整页重建；密钥和测试结果只换自己那一小块，免得用户正在打字的输入框丢掉光标。
    internal sealed class TextAIPage
    {
        public readonly LivePage Root;
        private readonly TextAITool tool;
        private ContentControl keyArea, testArea;
        /// 点"保存"或"清除"之后显示的一句结果。
        private string keyMessage;

        private static AISettings Settings => AISettings.Shared;

        public TextAIPage(TextAITool tool)
        {
            this.tool = tool;
            Root = new LivePage(Build,
                rebuild => { tool.ListChanged += rebuild; tool.TestChanged += RefreshTest; },
                rebuild => { tool.ListChanged -= rebuild; tool.TestChanged -= RefreshTest; tool.FlushSave(); });
        }

        private UIElement Build()
        {
            keyArea = new ContentControl { Focusable = false };
            testArea = new ContentControl { Focusable = false };
            RefreshKey();
            RefreshTest();
            return Ui.Page("AI 助手", "在任何软件里选中文字，按快捷键，让 AI 翻译、润色、解释或总结。", null,
                Connection(), CommandList(),
                Ui.Tips("怎么用",
                    "在任何软件里选中一段文字，按某条指令的快捷键。",
                    "回答出现在文字旁边的小窗口里。可以复制，也可以点“替换原文”把选中的文字换成回答。小窗口按 Esc 或点右上角关闭。",
                    "这些指令在截图的“问 AI”和剪贴板历史里也能用，不用另外设置。"));
        }

        // MARK: 接口设置

        private UIElement Connection()
        {
            var url = Ui.Input(Settings.BaseUrl, "服务商给的接口地址，通常以 /v1 结尾", tool.SetBaseUrl);
            var model = Ui.Input(Settings.Model, "服务商给的模型名，照原样填", tool.SetModel);
            var effort = Ui.Choice(AISettings.Efforts, Settings.Effort, tool.SetEffort);
            url.Width = model.Width = 380;
            effort.Width = 220;
            Name(url, "接口地址");
            Name(model, "模型");
            Name(effort, "思考等级");
            return Ui.Section("接口设置",
                "密钥存在系统的凭据管理器里，不在设置文件里，保存后这里也不会再显示它。\n" +
                "接口按 OpenAI 的格式调用。http:// 开头的地址不加密，建议只用在本机或内网。\n" +
                "使用时，选中的文字和截图会发给你在这里填的这个服务。",
                Ui.Line("接口地址", null, url),
                Ui.Line("模型", null, model),
                Ui.Line("思考等级", "让 AI 回答前“想”多久。想得越久通常答得越细，但更慢、更贵。模型不接受选的这一档时，会自动不带这个设置并提示。", effort),
                keyArea, testArea);
        }

        private void RefreshKey()
        {
            var input = new PasswordBox { Width = 220, VerticalAlignment = VerticalAlignment.Center };
            Name(input, "密钥");
            void Store(string key)
            {
                bool ok = tool.SetKey(key);
                keyMessage = key.Length == 0 ? (ok ? "已从凭据管理器里清除。" : "没有清除掉，请再试一次。") : ok ? null : "没有存进凭据管理器，请再试一次。";
                // 重建这一块，输入框随之清空，密钥不在界面上多留。
                RefreshKey();
            }
            void SaveInput() { if (input.Password.Trim().Length > 0) Store(input.Password); }
            var save = Ui.Button("保存", SaveInput);
            save.IsEnabled = false;
            input.PasswordChanged += (s, e) => save.IsEnabled = input.Password.Trim().Length > 0;
            input.KeyDown += (s, e) => { if (e.Key == Key.Enter) SaveInput(); };

            var state = Settings.HasKey ? "已保存到凭据管理器" : "未设置";
            var status = Ui.Row(5, Settings.HasKey ? Ui.Glyph(Glyphs.Good, 12, "Good") : null, Ui.Text(state, 12, Settings.HasKey ? "Good" : "Warn"),
                keyMessage == null ? null : Ui.Text(keyMessage, 12, "Dim"));
            var line = Ui.Line("密钥", "粘贴后点保存。", Ui.Row(8, input, save, Settings.HasKey ? Ui.Button("清除密钥", () => Store("")) : null));
            status.Margin = new Thickness(0, 4, 0, 0);
            keyArea.Content = Ui.Column(0, line, status);
        }

        private void RefreshTest()
        {
            var button = Ui.Button(tool.IsTesting ? "正在测试…" : "测试连接", tool.TestConnection);
            button.IsEnabled = !tool.IsTesting;
            testArea.Content = Ui.Column(8,
                Ui.Line("测试", "发一句很短的话，看接口通不通。", button),
                tool.TestAnswer == null ? null : Ui.Status("接口正常。AI 回答的是：" + AIClient.Shorten(tool.TestAnswer, 200), "Good"),
                tool.TestError == null ? null : Ui.Status(tool.TestError, "Bad"),
                tool.TestNote == null ? null : Ui.Status(tool.TestNote, "Warn"));
        }

        // MARK: 指令清单

        private UIElement CommandList()
        {
            var restore = Ui.Button("恢复预置指令", tool.RestorePresets);
            restore.ToolTip = "把删掉的预置指令（润色、解释、总结）补回来，不会动你改过的。";
            var rows = tool.Commands.Select(Row).ToList();
            rows.Add(Ui.Row(8, Ui.Button("添加指令", tool.Add, icon: Glyphs.Add), restore));
            return Ui.Section("指令清单", "点快捷键旁的“＋”可为同一条指令添加其他快捷键。选中的文字会随指令一起发给 AI。", rows.ToArray());
        }

        private UIElement Row(AICommand command)
        {
            FrameworkElement name;
            if (command.IsTranslate) name = Ui.Text(command.Name, bold: true);
            else
            {
                name = Ui.Input(command.Name, "名称", text => tool.SetName(command, text));
                name.Width = 150;
                Name(name, "指令名称");
            }
            name.HorizontalAlignment = HorizontalAlignment.Left;

            var delete = Ui.Button(null, () => tool.Delete(command), "Flat", Glyphs.Delete, "删除这条指令");
            // "翻译"不能删。按钮隐藏但保留位置，各行的快捷键才能对齐。
            if (command.IsTranslate) delete.Visibility = Visibility.Hidden;
            var shortcut = new ShortcutEditor(command.Name, command.Combo, () => tool.Registration(command), combo => tool.SetCombo(command, combo));
            var right = Ui.Row(6, shortcut, delete);
            right.HorizontalAlignment = HorizontalAlignment.Right;
            var head = new Grid();
            head.Children.Add(name);
            head.Children.Add(right);

            var prompt = Ui.Input(command.Prompt, "交给 AI 的要求，例如：把下面的文字改成正式的邮件语气", text => tool.SetPrompt(command, text));
            prompt.AcceptsReturn = true;
            prompt.TextWrapping = TextWrapping.Wrap;
            prompt.MinLines = 2;
            prompt.MaxLines = 6;
            prompt.VerticalContentAlignment = VerticalAlignment.Top;
            prompt.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
            Name(prompt, "交给 AI 的要求");

            return Ui.Column(8, head, prompt,
                command.IsTranslate ? Ui.Text("默认行为：选中的是中文就译成英文，其他语言译成中文。想换成别的规则，直接改上面这句话。", 12, "Dim") : null);
        }

        /// 给读屏软件用的名字。
        private static void Name(UIElement e, string name) => System.Windows.Automation.AutomationProperties.SetName(e, name);
    }
}
