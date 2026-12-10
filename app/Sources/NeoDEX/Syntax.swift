// Syntax colouring for the file editor: a few regular expressions per kind of file, coloured
// from the theme like the legacy editor (legacy/src/lib/editorTheme.ts).

import AppKit

enum TokenKind { case keyword, string, constant, comment, function, type, heading, tag, attribute }

/// How one kind of file is coloured.
struct Syntax {
    /// Coloured first, in this order; comments and strings then win over them.
    fileprivate let words: [(NSRegularExpression, TokenKind)]
    /// Comments and strings in one pass, left to right, so `//` in a string stays a string.
    fileprivate let commentsAndStrings: NSRegularExpression?
    fileprivate let commentGroups: Int
    /// Coloured last (JSON keys, which are strings).
    fileprivate let after: [(NSRegularExpression, TokenKind)]

    /// Files above this size aren't coloured, so typing stays quick.
    static let maxLength = 1_000_000

    @MainActor static func forFile(_ path: String) -> Syntax? {
        let name = (path as NSString).lastPathComponent.lowercased()
        let ext = (path as NSString).pathExtension.lowercased()
        let id = byName[name] ?? byExtension[ext]
        guard let id else { return nil }
        if let s = cache[id] { return s }
        let s = make(id)
        cache[id] = s
        return s
    }

    @MainActor private static var cache: [String: Syntax] = [:]

    /// Colour `storage` (plain text in `font`) with the theme's colours.
    func apply(to storage: NSTextStorage, font: NSFont, palette p: Palette) {
        let text = storage.string as NSString
        let full = NSRange(location: 0, length: text.length)
        let colours: [TokenKind: NSColor] = [
            .keyword: NSColor(p.accent), .string: NSColor(p.ok), .constant: NSColor(p.warn),
            .comment: NSColor(p.muted), .function: NSColor(p.text), .type: NSColor(p.accentDim),
            .heading: NSColor(p.accent), .tag: NSColor(p.accent), .attribute: NSColor(p.accentDim),
        ]
        let fm = NSFontManager.shared
        let italic = fm.convert(font, toHaveTrait: .italicFontMask)
        let bold = fm.convert(font, toHaveTrait: .boldFontMask)
        func paint(_ r: NSRange, _ kind: TokenKind) {
            storage.addAttribute(.foregroundColor, value: colours[kind]!, range: r)
            switch kind {
            case .comment: storage.addAttribute(.font, value: italic, range: r)
            case .function, .heading: storage.addAttribute(.font, value: bold, range: r)
            default: storage.addAttribute(.font, value: font, range: r)
            }
        }
        storage.beginEditing()
        storage.setAttributes([.font: font, .foregroundColor: NSColor(p.text)], range: full)
        for (re, kind) in words {
            re.enumerateMatches(in: text as String, range: full) { m, _, _ in
                if let m { paint(m.range(at: m.numberOfRanges > 1 ? 1 : 0), kind) }
            }
        }
        commentsAndStrings?.enumerateMatches(in: text as String, range: full) { m, _, _ in
            guard let m else { return }
            let isComment = commentGroups > 0 && (1...commentGroups).contains { m.range(at: $0).location != NSNotFound }
            paint(m.range, isComment ? .comment : .string)
        }
        for (re, kind) in after {
            re.enumerateMatches(in: text as String, range: full) { m, _, _ in
                if let m { paint(m.range, kind) }
            }
        }
        storage.endEditing()
    }
}

// MARK: Languages

private extension Syntax {
    static let byExtension: [String: String] = {
        var m: [String: String] = [:]
        let groups: [String: [String]] = [
            "swift": ["swift"], "rust": ["rs"], "go": ["go"], "zig": ["zig"],
            "js": ["js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx"],
            "c": ["c", "h", "cc", "cpp", "cxx", "hpp", "hh", "m", "mm"],
            "jvm": ["java", "kt", "kts", "scala", "cs", "dart", "groovy", "gradle"],
            "css": ["css", "scss", "sass", "less"],
            "python": ["py", "pyi"], "ruby": ["rb", "rake", "gemspec"],
            "shell": ["sh", "bash", "zsh", "fish", "command"],
            "config": ["toml", "yaml", "yml", "ini", "cfg", "conf", "env", "properties"],
            "json": ["json", "jsonc", "json5", "lock"],
            "sql": ["sql"],
            "markup": ["html", "htm", "xml", "plist", "svelte", "vue", "xib", "storyboard"],
            "markdown": ["md", "markdown", "mdx"],
        ]
        for (id, exts) in groups { for e in exts { m[e] = id } }
        return m
    }()

    static let byName: [String: String] = [
        "makefile": "shell", "dockerfile": "shell", ".zshrc": "shell", ".bashrc": "shell",
        ".bash_profile": "shell", ".profile": "shell", ".zprofile": "shell", ".zshenv": "shell",
        ".gitignore": "config", ".env": "config", ".gitconfig": "config", ".editorconfig": "config",
        "package.json": "json", "cargo.lock": "config",
    ]

    static let constants = ["true", "false", "nil", "null", "None", "True", "False", "undefined", "NULL", "NaN"]

    static let keywords: [String: [String]] = [
        "swift": ["let", "var", "func", "if", "else", "guard", "return", "for", "in", "while", "repeat", "switch", "case",
                  "default", "break", "continue", "struct", "class", "enum", "protocol", "extension", "import", "init",
                  "deinit", "self", "Self", "super", "static", "private", "fileprivate", "public", "internal", "open",
                  "final", "override", "mutating", "throws", "throw", "try", "catch", "do", "defer", "async", "await",
                  "where", "as", "is", "lazy", "weak", "unowned", "inout", "some", "any", "typealias", "subscript",
                  "get", "set", "willSet", "didSet", "actor", "nonisolated"],
        "rust": ["fn", "let", "mut", "const", "static", "if", "else", "match", "for", "in", "while", "loop", "break",
                 "continue", "return", "struct", "enum", "impl", "trait", "pub", "use", "mod", "crate", "self", "Self",
                 "super", "as", "where", "move", "ref", "type", "unsafe", "async", "await", "dyn", "extern"],
        "go": ["func", "package", "import", "var", "const", "type", "struct", "interface", "map", "chan", "go", "defer",
               "return", "if", "else", "for", "range", "switch", "case", "default", "break", "continue", "select",
               "fallthrough", "goto"],
        "zig": ["fn", "pub", "const", "var", "if", "else", "while", "for", "return", "struct", "enum", "union", "try",
                "catch", "defer", "errdefer", "comptime", "switch", "break", "continue", "orelse", "test", "inline"],
        "js": ["const", "let", "var", "function", "return", "if", "else", "for", "of", "in", "while", "do", "switch",
               "case", "default", "break", "continue", "new", "delete", "typeof", "instanceof", "class", "extends",
               "super", "this", "import", "export", "from", "as", "async", "await", "yield", "try", "catch", "finally",
               "throw", "interface", "type", "enum", "implements", "public", "private", "protected", "readonly",
               "static", "declare", "namespace", "keyof", "void"],
        "c": ["int", "char", "float", "double", "void", "long", "short", "unsigned", "signed", "struct", "union", "enum",
              "typedef", "static", "const", "extern", "return", "if", "else", "for", "while", "do", "switch", "case",
              "default", "break", "continue", "sizeof", "goto", "inline", "volatile", "class", "public", "private",
              "protected", "virtual", "template", "typename", "namespace", "using", "new", "delete", "this",
              "operator", "auto", "bool", "@interface", "@implementation", "@end", "@property"],
        "jvm": ["class", "interface", "extends", "implements", "public", "private", "protected", "static", "final",
                "abstract", "return", "if", "else", "for", "while", "do", "switch", "case", "default", "break",
                "continue", "new", "this", "super", "import", "package", "try", "catch", "finally", "throw", "throws",
                "void", "int", "boolean", "long", "double", "float", "char", "byte", "short", "var", "val", "fun",
                "when", "object", "override", "is", "in", "as", "namespace", "using", "def", "async", "await"],
        "python": ["def", "class", "return", "if", "elif", "else", "for", "in", "while", "with", "as", "import", "from",
                   "pass", "break", "continue", "try", "except", "finally", "raise", "lambda", "yield", "global",
                   "nonlocal", "assert", "del", "not", "and", "or", "is", "async", "await", "match", "case", "self"],
        "ruby": ["def", "end", "class", "module", "if", "elsif", "else", "unless", "while", "until", "for", "in", "do",
                 "return", "yield", "begin", "rescue", "ensure", "raise", "require", "self", "and", "or", "not",
                 "then", "case", "when", "attr_accessor", "attr_reader"],
        "shell": ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until", "case", "esac",
                  "function", "return", "local", "export", "source", "alias", "exit", "set", "unset", "readonly",
                  "echo", "cd", "eval", "exec", "shift", "trap"],
        "sql": ["select", "from", "where", "insert", "into", "values", "update", "set", "delete", "create", "table",
                "drop", "alter", "index", "join", "left", "right", "inner", "outer", "on", "group", "by", "order",
                "having", "limit", "as", "and", "or", "not", "is", "in", "primary", "key", "foreign", "references",
                "default", "distinct", "union", "all", "begin", "commit", "rollback", "with", "case", "when", "then",
                "else", "end", "exists", "integer", "text", "real", "varchar"],
    ]

    static func re(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    static func words(_ list: [String], caseInsensitive: Bool = false) -> NSRegularExpression {
        let alt = list.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        // `\b` doesn't work before `@`, so keywords are bounded by "not a word character".
        return re("(?<![\\w@])(?:\(alt))(?!\\w)", caseInsensitive ? [.caseInsensitive] : [])
    }

    static let number = re("(?<![\\w.])(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|\\d[\\d_]*(?:\\.\\d[\\d_]*)?(?:[eE][+-]?\\d+)?)(?![\\w.])")
    static let function = re("\\b([a-zA-Z_][A-Za-z0-9_]*)(?=\\s*\\()")
    static let type = re("\\b[A-Z][A-Za-z0-9_]*\\b")

    // Comments
    static let slashLine = "//[^\\n]*"
    static let slashBlock = "/\\*[\\s\\S]*?(?:\\*/|$)"
    static let hashLine = "(?<![\\w$\\\\{])#(?![{!])[^\\n]*"
    // Strings
    static let double = "\"(?:\\\\.|[^\"\\\\\\n])*\""
    static let single = "'(?:\\\\.|[^'\\\\\\n])*'"
    static let charLit = "'(?:\\\\.|[^'\\\\\\n])'"
    static let backtick = "`(?:\\\\.|[^`\\\\])*`"
    static let tripleDouble = "\"\"\"[\\s\\S]*?(?:\"\"\"|$)"
    static let tripleSingle = "'''[\\s\\S]*?(?:'''|$)"

    /// One regex: comment alternatives as groups 1…n, then strings (ungrouped).
    static func scan(comments: [String], strings: [String], _ options: NSRegularExpression.Options = []) -> (NSRegularExpression, Int) {
        let parts = comments.map { "(\($0))" } + strings.map { "(?:\($0))" }
        return (re(parts.joined(separator: "|"), options), comments.count)
    }

    static func code(_ id: String, comments: [String], strings: [String], extra: [(NSRegularExpression, TokenKind)] = []) -> Syntax {
        let (s, n) = scan(comments: comments, strings: strings)
        return Syntax(
            words: [(function, .function), (type, .type), (number, .constant), (words(constants), .constant),
                     (words(keywords[id] ?? []), .keyword)] + extra,
            commentsAndStrings: s, commentGroups: n, after: [])
    }

    static func make(_ id: String) -> Syntax {
        switch id {
        case "swift":
            return code(id, comments: [slashLine, slashBlock], strings: [tripleDouble, double],
                        extra: [(re("@\\w+"), .attribute), (re("#\\w+"), .keyword)])
        case "rust":
            return code(id, comments: [slashLine, slashBlock], strings: [double, charLit],
                        extra: [(re("#!?\\[[^\\]\\n]*\\]"), .attribute), (re("\\b\\w+!"), .function)])
        case "go", "zig":
            return code(id, comments: [slashLine, slashBlock], strings: [double, backtick, charLit])
        case "js":
            return code(id, comments: [slashLine, slashBlock], strings: [double, single, backtick])
        case "c":
            return code(id, comments: [slashLine, slashBlock], strings: [double, charLit],
                        extra: [(re("^\\s*#\\s*\\w+", [.anchorsMatchLines]), .keyword)])
        case "jvm":
            return code(id, comments: [slashLine, slashBlock], strings: [tripleDouble, double, charLit],
                        extra: [(re("@\\w+"), .attribute)])
        case "python":
            return code(id, comments: [hashLine], strings: [tripleDouble, tripleSingle, double, single],
                        extra: [(re("@[\\w.]+"), .attribute)])
        case "ruby":
            return code(id, comments: [hashLine], strings: [double, single], extra: [(re(":\\w+"), .constant)])
        case "shell":
            // Single quotes in the shell have no escapes: '\' is a whole string.
            let (s, n) = scan(comments: [hashLine], strings: [double, "'[^']*'"])
            return Syntax(words: [(number, .constant), (words(keywords[id]!), .keyword),
                                  (re("\\$\\{?[\\w@#?*!$-]+\\}?"), .attribute), (re("^\\s*[\\w-]+(?=\\s*\\(\\))", [.anchorsMatchLines]), .function)],
                          commentsAndStrings: s, commentGroups: n, after: [])
        case "config":
            let (s, n) = scan(comments: [hashLine, "(?:^|(?<=\\s));[^\\n]*"], strings: [double, single], [.anchorsMatchLines])
            return Syntax(words: [(number, .constant), (words(constants + ["yes", "no", "on", "off"]), .constant),
                                  (re("^\\s*\\[[^\\]\\n]*\\]+", [.anchorsMatchLines]), .heading),
                                  (re("^\\s*-?\\s*[\\w.\"'-]+(?=\\s*[=:](?:\\s|$))", [.anchorsMatchLines]), .attribute)],
                          commentsAndStrings: s, commentGroups: n, after: [])
        case "json":
            let (s, n) = scan(comments: [slashLine, slashBlock], strings: [double])
            return Syntax(words: [(number, .constant), (words(["true", "false", "null"]), .constant)],
                          commentsAndStrings: s, commentGroups: n,
                          after: [(re("\(double)(?=\\s*:)"), .attribute)])
        case "sql":
            let (s, n) = scan(comments: ["--[^\\n]*", slashBlock], strings: [single, double])
            return Syntax(words: [(function, .function), (number, .constant), (words(["null", "true", "false"], caseInsensitive: true), .constant),
                                  (words(keywords[id]!, caseInsensitive: true), .keyword)],
                          commentsAndStrings: s, commentGroups: n, after: [])
        case "css":
            let (s, n) = scan(comments: [slashBlock, "(?<!:)//[^\\n]*"], strings: [double, single])
            return Syntax(words: [(re("[\\w-]+(?=\\s*:[^:])"), .attribute), (re("@[\\w-]+"), .keyword),
                                  (re("#[0-9a-fA-F]{3,8}\\b"), .constant), (number, .constant),
                                  (re("\\$[\\w-]+|--[\\w-]+"), .type)],
                          commentsAndStrings: s, commentGroups: n, after: [])
        case "markup":
            let (s, n) = scan(comments: ["<!--[\\s\\S]*?(?:-->|$)"], strings: [double, single])
            return Syntax(words: [(re("</?[A-Za-z][\\w:.-]*|/?>"), .tag), (re("(?<=\\s)[\\w:@.-]+(?=\\s*=)"), .attribute),
                                  (re("&\\w+;"), .constant), (re("\\{[^}\\n]*\\}"), .keyword)],
                          commentsAndStrings: s, commentGroups: n, after: [])
        default: // markdown source
            let (s, _) = scan(comments: [], strings: ["```[\\s\\S]*?(?:```|$)", "`[^`\\n]+`"])
            return Syntax(words: [(re("^#{1,6}\\s[^\\n]*", [.anchorsMatchLines]), .heading),
                                  (re("^\\s*(?:[-*+]|\\d+\\.)\\s", [.anchorsMatchLines]), .keyword),
                                  (re("\\[[^\\]\\n]+\\]\\([^)\\n]+\\)"), .tag), (re("^>[^\\n]*", [.anchorsMatchLines]), .comment)],
                          commentsAndStrings: s, commentGroups: 0, after: [])
        }
    }
}
