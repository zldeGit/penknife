using System;
using System.Collections.Generic;
using System.Linq;

namespace Toolbox
{
    /// 一条 AI 指令：一句交给 AI 的话，加一个名字，可以配多组快捷键。
    public sealed class AICommand
    {
        public string Id = Guid.NewGuid().ToString("D");
        public string Name;
        /// 交给 AI 的要求。要处理的内容会附在它后面。
        public string Prompt;
        public ShortcutBindings Combo;

        // 预置指令用固定编号，用户改了名之后仍认得出哪些已经在清单里。编号和 Mac 版一致。
        public const string TranslateId = "00000000-0000-0000-0000-00000000a001", PolishId = "00000000-0000-0000-0000-00000000a002",
            ExplainId = "00000000-0000-0000-0000-00000000a003", SummarizeId = "00000000-0000-0000-0000-00000000a004";

        public bool IsTranslate => Id == TranslateId;

        public static List<AICommand> Presets() => new List<AICommand>
        {
            new AICommand { Id = TranslateId, Name = "翻译", Prompt = "把下面的内容翻译一下：如果它是中文，就译成英文；如果是其他语言，就译成中文。只输出译文，不要解释，不要加引号。" },
            new AICommand { Id = PolishId, Name = "润色", Prompt = "在不改变原意和语言的前提下，把下面的文字改得更通顺、更简洁。只输出改好的文字。" },
            new AICommand { Id = ExplainId, Name = "解释", Prompt = "用简单直白的中文解释下面的内容。如果是报错信息，说明原因和通常的解决办法。" },
            new AICommand { Id = SummarizeId, Name = "总结", Prompt = "用中文总结下面内容的要点，分条列出，尽量简短。" },
        };

        public Dictionary<string, object> ToJson() => new Dictionary<string, object> { ["id"] = Id, ["name"] = Name, ["prompt"] = Prompt, ["combo"] = Combo?.ToJson() };

        public static AICommand FromJson(object o)
        {
            var d = o.Dict();
            return d.Str("name") == null ? null : new AICommand { Id = d.Str("id", Guid.NewGuid().ToString("D")).ToLowerInvariant(), Name = d.Str("name"), Prompt = d.Str("prompt", ""), Combo = ShortcutBindings.FromJson(d.Get("combo")) };
        }
    }

    /// AI 的全部设置：接口地址、模型、密钥，以及指令清单。各个工具共用这一份。
    public sealed class AISettings
    {
        // 放在单独的类里，第一次真正用到时才建。直接写成这里的静态字段会抢在 KeyAccount 赋值之前执行，读不到密钥。
        private static class Holder { internal static readonly AISettings Value = new AISettings(); }
        public static AISettings Shared => Holder.Value;
        private const string FileName = "ai.json";
        public static string KeyAccount = "ai-api-key";

        public string BaseUrl = "", Model = "";
        /// 思考等级，存的是发给接口的原值；空字符串表示不指定。默认"不思考"，求快。
        public string Effort = "none";
        public List<AICommand> Commands = AICommand.Presets();
        public bool HasKey { get; private set; }

        /// 保存密钥时通知剪贴板历史：如果记了这段内容，请删掉。
        public event Action<string> SecretSaved;

        public static readonly KeyValuePair<string, string>[] Efforts = new[]
        {
            new[] { "none", "不思考" }, new[] { "minimal", "极少" }, new[] { "low", "低" }, new[] { "medium", "中" },
            new[] { "high", "高" }, new[] { "xhigh", "最高" }, new[] { "", "不指定（由服务自己决定）" },
        }.Select(p => new KeyValuePair<string, string>(p[0], p[1])).ToArray();

        private AISettings() { Reload(); }

        public void Reload()
        {
            if (SettingsFile.Load(FileName) is Dictionary<string, object> d)
            {
                BaseUrl = d.Str("baseURL", "");
                Model = d.Str("model", "");
                Effort = d.Str("reasoningEffort", "none");
                Commands = d.List("commands").Select(AICommand.FromJson).Where(c => c != null).ToList();
            }
            // "翻译"别处要按编号直接调用，设置文件里缺了就补回来。
            if (Commands.All(c => !c.IsTranslate)) Commands.Insert(0, AICommand.Presets()[0]);
            HasKey = SecretStore.Read(KeyAccount) != null;
        }

        public bool IsConfigured => BaseUrl.Trim().Length > 0 && Model.Trim().Length > 0 && HasKey;

        public void Save() => SettingsFile.Save(FileName, new Dictionary<string, object>
        {
            ["baseURL"] = BaseUrl, ["model"] = Model, ["reasoningEffort"] = Effort, ["commands"] = Commands.Select(c => c.ToJson()).ToList(),
        });

        /// 传空字符串表示删除。以凭据管理器里实际有没有为准，返回是否符合预期。
        public bool SetKey(string key)
        {
            key = key.Trim();
            bool ok = SecretStore.Write(KeyAccount, key);
            // 密钥多半是复制过来的，让剪贴板历史把记下的那一条删掉。
            if (key.Length > 0) SecretSaved?.Invoke(key);
            HasKey = SecretStore.Read(KeyAccount) != null;
            return ok && HasKey == key.Length > 0;
        }

        /// 只在真正发请求时调用，不要写进日志。
        public string Key() => SecretStore.Read(KeyAccount);
    }
}
