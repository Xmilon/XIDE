// XIDE: more editor themes. The palettes are published under open licences by
// their authors (THIRD_PARTY_NOTICES.md); which colour paints what is XIDE's choice.

extension EditorTheme {
    private static func make(_ name: String, _ background: String, _ foreground: String, selection: String, line: String, keyword: String, comment: String,
                             string: String, number: String, preprocessor: String, attribute: String, type: String, console: String) -> EditorTheme {
        EditorTheme(name: name, fontName: "", fontSize: 13, background: background, foreground: foreground, selection: selection, currentLine: line,
                    tokens: ["keyword": keyword, "comment": comment, "docComment": comment, "string": string, "number": number,
                             "preprocessor": preprocessor, "attribute": attribute, "typeName": type],
                    consoleFontName: "", consoleFontSize: 11, consoleBackground: console, consoleText: foreground)
    }

    /// XIDE's own: a night blue cockpit with silver text and amber numbers,
    /// after German sports cars. Its photo is the user's own file.
    private static let jack: EditorTheme = {
        var t = make("Jack", "#0C1829", "#D5DCE6", selection: "#1F4A86", line: "#14253F", keyword: "#4DA3FF", comment: "#93A7C0", string: "#F2777F", number: "#FFA94D",
                     preprocessor: "#B7A6FF", attribute: "#C3CEDC", type: "#8FD0FF", console: "#091322")
        t.fontName = "JetBrains Mono"
        t.consoleFontName = t.fontName
        t.chrome = "#10203A"
        t.accent = "#1C69D4"
        t.picture = "Jack.png"
        return t
    }()

    static let more: [EditorTheme] = [
        make("Catppuccin Latte", "#EFF1F5", "#4C4F69", selection: "#BCC0CC", line: "#E6E9EF", keyword: "#8839EF", comment: "#7C7F93", string: "#40A02B", number: "#FE640B",
             preprocessor: "#EA76CB", attribute: "#179299", type: "#DF8E1D", console: "#E6E9EF"),
        make("Catppuccin Mocha", "#1E1E2E", "#CDD6F4", selection: "#45475A", line: "#2A2B3C", keyword: "#CBA6F7", comment: "#9399B2", string: "#A6E3A1", number: "#FAB387",
             preprocessor: "#F5C2E7", attribute: "#94E2D5", type: "#F9E2AF", console: "#181825"),
        make("Dracula", "#282A36", "#F8F8F2", selection: "#44475A", line: "#343746", keyword: "#FF79C6", comment: "#6272A4", string: "#F1FA8C", number: "#BD93F9",
             preprocessor: "#FFB86C", attribute: "#50FA7B", type: "#8BE9FD", console: "#21222C"),
        make("Everforest", "#2D353B", "#D3C6AA", selection: "#475258", line: "#343F44", keyword: "#E67E80", comment: "#859289", string: "#A7C080", number: "#D699B6",
             preprocessor: "#83C092", attribute: "#E69875", type: "#DBBC7F", console: "#232A2E"),
        make("Gruvbox Dark", "#282828", "#EBDBB2", selection: "#504945", line: "#3C3836", keyword: "#FB4934", comment: "#928374", string: "#B8BB26", number: "#D3869B",
             preprocessor: "#8EC07C", attribute: "#FE8019", type: "#FABD2F", console: "#1D2021"),
        make("Gruvbox Light", "#FBF1C7", "#3C3836", selection: "#D5C4A1", line: "#EBDBB2", keyword: "#9D0006", comment: "#928374", string: "#79740E", number: "#8F3F71",
             preprocessor: "#427B58", attribute: "#AF3A03", type: "#B57614", console: "#F9F5D7"),
        jack,
        make("Kanagawa", "#1F1F28", "#DCD7BA", selection: "#2D4F67", line: "#2A2A37", keyword: "#957FB8", comment: "#727169", string: "#98BB6C", number: "#D27E99",
             preprocessor: "#E46876", attribute: "#E6C384", type: "#7AA89F", console: "#16161D"),
        make("Nord", "#2E3440", "#D8DEE9", selection: "#434C5E", line: "#3B4252", keyword: "#81A1C1", comment: "#616E88", string: "#A3BE8C", number: "#B48EAD",
             preprocessor: "#5E81AC", attribute: "#D08770", type: "#8FBCBB", console: "#272C36"),
        make("One Dark", "#282C34", "#ABB2BF", selection: "#3E4451", line: "#2C313C", keyword: "#C678DD", comment: "#5C6370", string: "#98C379", number: "#D19A66",
             preprocessor: "#61AFEF", attribute: "#56B6C2", type: "#E5C07B", console: "#21252B"),
        make("Rosé Pine", "#191724", "#E0DEF4", selection: "#403D52", line: "#21202E", keyword: "#31748F", comment: "#6E6A86", string: "#F6C177", number: "#EBBCBA",
             preprocessor: "#EB6F92", attribute: "#C4A7E7", type: "#9CCFD8", console: "#1F1D2E"),
        make("Solarized Dark", "#002B36", "#839496", selection: "#0A4755", line: "#073642", keyword: "#859900", comment: "#586E75", string: "#2AA198", number: "#D33682",
             preprocessor: "#CB4B16", attribute: "#6C71C4", type: "#B58900", console: "#073642"),
        make("Solarized Light", "#FDF6E3", "#657B83", selection: "#DDD6C1", line: "#EEE8D5", keyword: "#859900", comment: "#93A1A1", string: "#2AA198", number: "#D33682",
             preprocessor: "#CB4B16", attribute: "#6C71C4", type: "#B58900", console: "#EEE8D5"),
        make("Tokyo Night", "#1A1B26", "#C0CAF5", selection: "#283457", line: "#292E42", keyword: "#BB9AF7", comment: "#565F89", string: "#9ECE6A", number: "#FF9E64",
             preprocessor: "#7DCFFF", attribute: "#E0AF68", type: "#2AC3DE", console: "#16161E"),
    ]
}
