import Foundation

/// 目标语言（官方 33+ 语言，全称用于提示词）。
struct Language: Identifiable, Hashable {
    let code: String
    let english: String // 英文全称，用于英文提示词
    let chinese: String // 中文名，用于中文提示词
    var id: String { code }
}

/// 官方推荐采样参数（1.8B/7B）。
struct SamplingParams: Equatable {
    let temperature: Double
    let topP: Double
    let topK: Int
    let repetitionPenalty: Double
    let maxTokens: Int
}

/// 提示词模板。不同模型模板不同，后续换模型在此扩展。
enum PromptTemplate {
    case hyMT2
    case hyMT3

    func build(text: String, targetName: String, chinesePrompt: Bool) -> String {
        switch self {
        case .hyMT2, .hyMT3:
            // 官方默认翻译模板（Hy-MT3 与 Hy-MT2 的默认翻译指令一致）：
            // Hy-MT2: https://github.com/Tencent-Hunyuan/Hy-MT2
            // Hy-MT3: https://github.com/Tencent-Hunyuan/Hy-MT3
            if chinesePrompt {
                return "将以下文本翻译为 \(targetName)，注意只需要输出翻译后的结果，不要额外解释：\n\n\(text)"
            }
            return "Translate the following text into \(targetName). Note that you should only output the translated result without any additional explanation:\n\n\(text)"
        }
    }
}

/// 请求端点。不同模型/GGUF 的 chat template 支持情况不同。
enum EngineEndpoint {
    case chatCompletions // OpenAI 兼容 /v1/chat/completions（需 GGUF 内嵌 chat template）
    case completion      // 原始 /completion（llama.cpp 官方推荐用法，无需 template）

    var path: String {
        switch self {
        case .chatCompletions: return "v1/chat/completions"
        case .completion: return "completion"
        }
    }
}

/// 模型下载源。
enum DownloadSource: String, CaseIterable, Identifiable {
    case huggingface
    case hfMirror
    case modelscope

    var id: String { rawValue }

    var label: String {
        switch self {
        case .huggingface: return "HuggingFace"
        case .hfMirror: return "HF Mirror"
        case .modelscope: return "modelscope（国内推荐）"
        }
    }

    /// 模型文件下载 URL（modelscope 用 master 分支，其余用 main）。
    func url(repoPath: String, fileName: String) -> URL {
        switch self {
        case .huggingface:
            return URL(string: "https://huggingface.co/\(repoPath)/resolve/main/\(fileName)")!
        case .hfMirror:
            return URL(string: "https://hf-mirror.com/\(repoPath)/resolve/main/\(fileName)")!
        case .modelscope:
            return URL(string: "https://modelscope.cn/models/\(repoPath)/resolve/master/\(fileName)")!
        }
    }
}

/// 模型档案：描述一个模型如何下载、加载、构造提示词、请求与解析。
/// 换模型 = 新增一个 profile 并切换，引擎/下载/UI 均不感知差异。
struct ModelProfile: Identifiable {
    let id: String
    /// 模型家族（设置里「翻译模型」下拉显示，如 Hy-MT3-1.8B / Hy-MT2-1.8B）
    let family: String
    /// 量化档显示（如 Q4_K_M (1.35GB)）
    let name: String
    /// HuggingFace / HF Mirror 仓库
    let repoPath: String
    /// ModelScope 仓库（官方在 ModelScope 与 HuggingFace 的组织名可能不同；nil 表示同 repoPath）
    var modelscopeRepoPath: String? = nil
    let fileName: String
    let sizeBytes: Int64
    let template: PromptTemplate
    let endpoint: EngineEndpoint
    let sampling: SamplingParams
    let languages: [Language]

    /// 完整显示名（家族 + 量化档）
    var displayName: String { "\(family) · \(name)" }

    /// 按下载源解析仓库路径（ModelScope 上腾讯官方仓库名与 HuggingFace 不同）。
    func repoPath(for source: DownloadSource) -> String {
        source == .modelscope ? (modelscopeRepoPath ?? repoPath) : repoPath
    }

    /// 按下载源生成模型文件下载 URL。
    func downloadURL(for source: DownloadSource) -> URL {
        source.url(repoPath: repoPath(for: source), fileName: fileName)
    }

    /// 文件是否完整可用：存在 + 大小与预期一致 + GGUF 头部 magic 校验。
    /// 残缺文件（下载中断/被截断）大小不符或头部损坏，会正确识别为"未下载"，
    /// 避免引擎加载残缺文件卡在启动中。
    func isDownloaded(at url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size == sizeBytes else { return false }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return handle.readData(ofLength: 4) == Data([0x47, 0x47, 0x55, 0x46]) // "GGUF"
    }
}

// MARK: - 内置模型列表

extension ModelProfile {
    /// Hy-MT3-1.8B：腾讯混元官方 GGUF（HuggingFace 组织 tencent，ModelScope 组织 Tencent-Hunyuan）
    static let hyMT3RepoPath = "tencent/Hy-MT3-1.8B-GGUF"
    static let hyMT3ModelScopeRepoPath = "Tencent-Hunyuan/Hy-MT3-1.8B-GGUF"
    /// Hy-MT2-1.8B：unsloth 量化版（两个源仓库同名）
    static let hyMT2RepoPath = "unsloth/Hy-MT2-1.8B-GGUF"

    /// 1.8B 官方推荐采样参数（Hy-MT2 与 Hy-MT3-1.8B 相同）
    private static let sampling1_8B = SamplingParams(
        temperature: 0.7, topP: 0.6, topK: 20, repetitionPenalty: 1.05, maxTokens: 4096)

    // Hy-MT3-1.8B（2026-11 发布，官方 GGUF 提供 Q4_K_M / Q8_0 两档）
    static let hyMT3Q4KM = ModelProfile(
        id: "hy-mt3-1.8b-q4-k-m",
        family: "Hy-MT3-1.8B",
        name: "Q4_K_M (1.35GB)",
        repoPath: hyMT3RepoPath,
        modelscopeRepoPath: hyMT3ModelScopeRepoPath,
        fileName: "Hy-MT3-1.8B-Q4_K_M.gguf",
        sizeBytes: 1_348_432_160,
        template: .hyMT3,
        endpoint: .chatCompletions,
        sampling: sampling1_8B,
        languages: ModelProfile.hyMT3Languages
    )
    static let hyMT3Q8_0 = ModelProfile(
        id: "hy-mt3-1.8b-q8-0",
        family: "Hy-MT3-1.8B",
        name: "Q8_0 (1.91GB)",
        repoPath: hyMT3RepoPath,
        modelscopeRepoPath: hyMT3ModelScopeRepoPath,
        fileName: "Hy-MT3-1.8B-Q8_0.gguf",
        sizeBytes: 1_908_528_448,
        template: .hyMT3,
        endpoint: .chatCompletions,
        sampling: sampling1_8B,
        languages: ModelProfile.hyMT3Languages
    )

    // Hy-MT2-1.8B（unsloth 量化档）
    static let hyMT2IQ2M = ModelProfile(
        id: "hy-mt2-1.8b-iq2-m",
        family: "Hy-MT2-1.8B",
        name: "IQ2_M (690MB)",
        repoPath: hyMT2RepoPath,
        fileName: "Hy-MT2-1.8B-UD-IQ2_M.gguf",
        sizeBytes: 722_666_176,
        template: .hyMT2,
        endpoint: .chatCompletions,
        sampling: sampling1_8B,
        languages: ModelProfile.allLanguages
    )
    static let hyMT2Q3KM = ModelProfile(
        id: "hy-mt2-1.8b-q3-k-m",
        family: "Hy-MT2-1.8B",
        name: "Q3_K_M (907MB)",
        repoPath: hyMT2RepoPath,
        fileName: "Hy-MT2-1.8B-Q3_K_M.gguf",
        sizeBytes: 951_022_560,
        template: .hyMT2,
        endpoint: .chatCompletions,
        sampling: sampling1_8B,
        languages: ModelProfile.allLanguages
    )
    static let hyMT2Q4KM = ModelProfile(
        id: "hy-mt2-1.8b-q4-k-m",
        family: "Hy-MT2-1.8B",
        name: "Q4_K_M (1.08GB)",
        repoPath: hyMT2RepoPath,
        fileName: "Hy-MT2-1.8B-Q4_K_M.gguf",
        sizeBytes: 1_133_081_568,
        template: .hyMT2,
        endpoint: .chatCompletions,
        sampling: sampling1_8B,
        languages: ModelProfile.allLanguages
    )

    /// 可选模型列表（新模型 Hy-MT3 排在前面；老用户已持久化 selectedModelID 不受顺序影响）
    static let available: [ModelProfile] = [
        hyMT3Q4KM,
        hyMT3Q8_0,
        hyMT2IQ2M,
        hyMT2Q3KM,
        hyMT2Q4KM,
    ]

    /// 默认模型（Hy-MT3-1.8B Q4_K_M，官方推荐 4-bit 档）
    static let hyMT3 = hyMT3Q4KM
    /// Hy-MT2 默认档（IQ2_M，体积最小）
    static let hyMT2 = hyMT2IQ2M
}

// MARK: - 官方语言表（全称）

extension ModelProfile {
    static let allLanguages: [Language] = [
        Language(code: "zh", english: "Chinese", chinese: "中文"),
        Language(code: "en", english: "English", chinese: "英语"),
        Language(code: "fr", english: "French", chinese: "法语"),
        Language(code: "pt", english: "Portuguese", chinese: "葡萄牙语"),
        Language(code: "es", english: "Spanish", chinese: "西班牙语"),
        Language(code: "ja", english: "Japanese", chinese: "日语"),
        Language(code: "tr", english: "Turkish", chinese: "土耳其语"),
        Language(code: "ru", english: "Russian", chinese: "俄语"),
        Language(code: "ar", english: "Arabic", chinese: "阿拉伯语"),
        Language(code: "ko", english: "Korean", chinese: "韩语"),
        Language(code: "th", english: "Thai", chinese: "泰语"),
        Language(code: "it", english: "Italian", chinese: "意大利语"),
        Language(code: "de", english: "German", chinese: "德语"),
        Language(code: "vi", english: "Vietnamese", chinese: "越南语"),
        Language(code: "ms", english: "Malay", chinese: "马来语"),
        Language(code: "id", english: "Indonesian", chinese: "印度尼西亚语"),
        Language(code: "tl", english: "Tagalog", chinese: "他加禄语"),
        Language(code: "hi", english: "Hindi", chinese: "印地语"),
        Language(code: "pl", english: "Polish", chinese: "波兰语"),
        Language(code: "cs", english: "Czech", chinese: "捷克语"),
        Language(code: "nl", english: "Dutch", chinese: "荷兰语"),
        Language(code: "km", english: "Khmer", chinese: "高棉语"),
        Language(code: "my", english: "Burmese", chinese: "缅甸语"),
        Language(code: "fa", english: "Persian", chinese: "波斯语"),
        Language(code: "gu", english: "Gujarati", chinese: "古吉拉特语"),
        Language(code: "ur", english: "Urdu", chinese: "乌尔都语"),
        Language(code: "te", english: "Telugu", chinese: "泰卢固语"),
        Language(code: "mr", english: "Marathi", chinese: "马拉地语"),
        Language(code: "he", english: "Hebrew", chinese: "希伯来语"),
        Language(code: "bn", english: "Bengali", chinese: "孟加拉语"),
        Language(code: "ta", english: "Tamil", chinese: "泰米尔语"),
        Language(code: "uk", english: "Ukrainian", chinese: "乌克兰语"),
        Language(code: "bo", english: "Tibetan", chinese: "藏语"),
        Language(code: "kk", english: "Kazakh", chinese: "哈萨克语"),
        Language(code: "mn", english: "Mongolian", chinese: "蒙古语"),
        Language(code: "ug", english: "Uyghur", chinese: "维吾尔语"),
    ]

    /// Hy-MT3 官方语言表（102 种，含 Hy-MT2 的 38 种与新增 64 种；名称遵循官方文档）
    /// 常用语言顺序与 Hy-MT2 表一致（English 在 index 1），新增语言排在后面。
    static let hyMT3Languages: [Language] = [
        Language(code: "zh", english: "Chinese", chinese: "中文"),
        Language(code: "en", english: "English", chinese: "英语"),
        Language(code: "fr", english: "French", chinese: "法语"),
        Language(code: "pt", english: "Portuguese", chinese: "葡萄牙语"),
        Language(code: "es", english: "Spanish", chinese: "西班牙语"),
        Language(code: "ja", english: "Japanese", chinese: "日语"),
        Language(code: "tr", english: "Turkish", chinese: "土耳其语"),
        Language(code: "ru", english: "Russian", chinese: "俄语"),
        Language(code: "ar", english: "Arabic", chinese: "阿拉伯语"),
        Language(code: "ko", english: "Korean", chinese: "韩语"),
        Language(code: "th", english: "Thai", chinese: "泰语"),
        Language(code: "it", english: "Italian", chinese: "意大利语"),
        Language(code: "de", english: "German", chinese: "德语"),
        Language(code: "vi", english: "Vietnamese", chinese: "越南语"),
        Language(code: "ms", english: "Malay", chinese: "马来语"),
        Language(code: "id", english: "Indonesian", chinese: "印尼语"),
        Language(code: "tl", english: "Filipino", chinese: "菲律宾语"),
        Language(code: "hi", english: "Hindi", chinese: "印地语"),
        Language(code: "pl", english: "Polish", chinese: "波兰语"),
        Language(code: "cs", english: "Czech", chinese: "捷克语"),
        Language(code: "nl", english: "Dutch", chinese: "荷兰语"),
        Language(code: "km", english: "Khmer", chinese: "高棉语"),
        Language(code: "my", english: "Burmese", chinese: "缅甸语"),
        Language(code: "fa", english: "Persian", chinese: "波斯语"),
        Language(code: "gu", english: "Gujarati", chinese: "古吉拉特语"),
        Language(code: "ur", english: "Urdu", chinese: "乌尔都语"),
        Language(code: "te", english: "Telugu", chinese: "泰卢固语"),
        Language(code: "mr", english: "Marathi", chinese: "马拉地语"),
        Language(code: "he", english: "Hebrew", chinese: "希伯来语"),
        Language(code: "bn", english: "Bengali", chinese: "孟加拉语"),
        Language(code: "ta", english: "Tamil", chinese: "泰米尔语"),
        Language(code: "uk", english: "Ukrainian", chinese: "乌克兰语"),
        Language(code: "bo", english: "Tibetan", chinese: "藏语"),
        Language(code: "kk", english: "Arabic Kazakh", chinese: "阿拉伯字母哈萨克语"),
        Language(code: "mn", english: "Traditional Mongolian", chinese: "传统蒙古语"),
        Language(code: "ug", english: "Uyghur", chinese: "维吾尔语"),
        Language(code: "zh-TR", english: "Traditional Chinese", chinese: "繁体中文"),
        Language(code: "yue", english: "Cantonese", chinese: "粤语"),
        Language(code: "el", english: "Greek", chinese: "希腊语"),
        Language(code: "cy", english: "Welsh", chinese: "威尔士语"),
        Language(code: "si", english: "Sinhala", chinese: "僧伽罗语"),
        Language(code: "ro", english: "Romanian", chinese: "罗马尼亚语"),
        Language(code: "ca", english: "Catalan", chinese: "加泰罗尼亚语"),
        Language(code: "pa", english: "Punjabi", chinese: "旁遮普语"),
        Language(code: "hu", english: "Hungarian", chinese: "匈牙利语"),
        Language(code: "gl", english: "Galician", chinese: "加利西亚语"),
        Language(code: "sd", english: "Sindhi", chinese: "信德语"),
        Language(code: "bg", english: "Bulgarian", chinese: "保加利亚语"),
        Language(code: "eu", english: "Basque", chinese: "巴斯克语"),
        Language(code: "as", english: "Assamese", chinese: "阿萨姆语"),
        Language(code: "sr", english: "Serbian", chinese: "塞尔维亚语"),
        Language(code: "af", english: "Afrikaans", chinese: "南非荷兰语"),
        Language(code: "or", english: "Odia", chinese: "奥里亚语"),
        Language(code: "hr", english: "Croatian", chinese: "克罗地亚语"),
        Language(code: "lb", english: "Luxembourgish", chinese: "卢森堡语"),
        Language(code: "kn", english: "Kannada", chinese: "卡纳达语"),
        Language(code: "sk", english: "Slovak", chinese: "斯洛伐克语"),
        Language(code: "mt", english: "Maltese", chinese: "马耳他语"),
        Language(code: "ml", english: "Malayalam", chinese: "马拉雅拉姆语"),
        Language(code: "sl", english: "Slovenian", chinese: "斯洛文尼亚语"),
        Language(code: "eo", english: "Esperanto", chinese: "世界语"),
        Language(code: "sa", english: "Sanskrit", chinese: "梵语"),
        Language(code: "sq", english: "Albanian", chinese: "阿尔巴尼亚语"),
        Language(code: "yi", english: "Yiddish", chinese: "意第绪语"),
        Language(code: "lo", english: "Lao", chinese: "老挝语"),
        Language(code: "mk", english: "Macedonian", chinese: "马其顿语"),
        Language(code: "hy", english: "Armenian", chinese: "亚美尼亚语"),
        Language(code: "jv", english: "Javanese", chinese: "爪哇语"),
        Language(code: "be", english: "Belarusian", chinese: "白俄罗斯语"),
        Language(code: "ka", english: "Georgian", chinese: "格鲁吉亚语"),
        Language(code: "su", english: "Sundanese", chinese: "巽他语"),
        Language(code: "lt", english: "Lithuanian", chinese: "立陶宛语"),
        Language(code: "az", english: "Azerbaijani", chinese: "阿塞拜疆语"),
        Language(code: "ceb", english: "Cebuano", chinese: "宿务语"),
        Language(code: "lv", english: "Latvian", chinese: "拉脱维亚语"),
        Language(code: "uz", english: "Uzbek", chinese: "乌兹别克语"),
        Language(code: "war", english: "Waray", chinese: "瓦瑞语"),
        Language(code: "et", english: "Estonian", chinese: "爱沙尼亚语"),
        Language(code: "ky", english: "Kyrgyz", chinese: "吉尔吉斯语"),
        Language(code: "sw", english: "Swahili", chinese: "斯瓦希里语"),
        Language(code: "fi", english: "Finnish", chinese: "芬兰语"),
        Language(code: "tk", english: "Turkmen", chinese: "土库曼语"),
        Language(code: "am", english: "Amharic", chinese: "阿姆哈拉语"),
        Language(code: "sv", english: "Swedish", chinese: "瑞典语"),
        Language(code: "tg", english: "Tajik", chinese: "塔吉克语"),
        Language(code: "so", english: "Somali", chinese: "索马里语"),
        Language(code: "da", english: "Danish", chinese: "丹麦语"),
        Language(code: "tt", english: "Tatar", chinese: "鞑靼语"),
        Language(code: "mg", english: "Malagasy", chinese: "马达加斯加语"),
        Language(code: "nb", english: "Norwegian", chinese: "挪威语"),
        Language(code: "ba", english: "Bashkir", chinese: "巴什基尔语"),
        Language(code: "ht", english: "Haitian Creole", chinese: "海地克里奥尔语"),
        Language(code: "nn", english: "Norwegian Nynorsk", chinese: "新挪威语"),
        Language(code: "ku", english: "Kurdish", chinese: "库尔德语"),
        Language(code: "is", english: "Icelandic", chinese: "冰岛语"),
        Language(code: "ckb", english: "Central Kurdish", chinese: "中库尔德语"),
        Language(code: "ga", english: "Irish", chinese: "爱尔兰语"),
        Language(code: "ps", english: "Pashto", chinese: "普什图语"),
        Language(code: "gd", english: "Scottish Gaelic", chinese: "苏格兰盖尔语"),
        Language(code: "ne", english: "Nepali", chinese: "尼泊尔语"),
        Language(code: "kk-Cyrl", english: "Cyrillic Kazakh", chinese: "西里尔哈萨克语"),
        Language(code: "mn-Cyrl", english: "Cyrillic Mongolian", chinese: "西里尔蒙古语"),
    ]
}
