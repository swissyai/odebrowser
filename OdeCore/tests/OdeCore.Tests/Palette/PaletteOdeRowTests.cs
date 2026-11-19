using System.Text;

using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// Doing is a command, explaining is help: text that names something Ode can
/// do leads with doing it, as "settings" opens Settings and "sidebar" shows or
/// hides the sidebar; a word that is also a common search, as "archive" or
/// "notes", keeps Return on the search with Ode's row right under it, above
/// any dictionary entry; one ordinary word alone does not run a command it
/// only begins; and a command that closes, clears or archives leads only when
/// the text is one of its names whole.
public sealed partial class BrowserContractsTests {
    #region Actions - Ode's own rows

    [Theory]
    [InlineData("settings", "settingsPage", "general")]
    [InlineData("Preferences", "settingsPage", "general")]
    [InlineData("shortcuts", "settingsPage", "shortcuts")]
    [InlineData("downloads", "command", "showDownloads")]
    [InlineData("history", "command", "showHistory")]
    [InlineData("print", "command", "printPage")]
    [InlineData("devtools", "command", "webInspectorInstructions")]
    [InlineData("incognito", "command", "newPrivateWindow")]
    [InlineData("sidebar", "command", "toggleSidebar")]
    [InlineData("reload", "command", "reloadPage")]
    public void TextThatNamesWhatOdeDoesLeadsWithDoingIt(string text, string kind, string target) {
        var first = OdeRows(text)[0];

        Assert.Equal((kind, target), (first.Kind.Name, first.Command?.Name ?? first.SettingsPage));
        Assert.DoesNotContain(OdeRows(text), row => row.Kind == PaletteRowKind.Answer);
    }

    /// A word that is also a common search keeps Return on the search, with
    /// Ode's row for it directly under, above the dictionary's entry for it.
    [Theory]
    [InlineData("archive", "showArchive", null)]
    [InlineData("notes", null, "arc-notes")]
    [InlineData("download", "showDownloads", null)]
    [InlineData("sleep", null, "unload-tab")]
    public void ACommonSearchKeepsReturnWithOdesRowDirectlyUnderIt(string text, string? command, string? answer) {
        var rows = OdeRows(text);

        Assert.Equal(PaletteRowKind.Search, rows[0].Kind);
        Assert.Equal((command, answer), (rows[1].Command?.Name, rows[1].Answer?.Id));
        Assert.Equal(PaletteCardKind.Definition, rows[2].Card?.Kind);
    }

    /// Settings itself names the menu it lives in, as a command row names its
    /// menu, and the palette tells it from its pages by what it opens, not by
    /// its text.
    [Fact]
    public void SettingsItselfNamesTheOdeMenuAndIsToldFromItsPages() {
        var settings = OdeRows("settings")[0];
        var general = Assert.Single(OdeRows("general"), row => row.Kind == PaletteRowKind.SettingsPage);

        Assert.Equal(("Settings", "Ode", "general", true), (settings.Title, settings.Subtitle, settings.SettingsPage, settings.OpensSettings));
        Assert.Equal(("General", "Settings", false), (general.Title, general.Subtitle, general.OpensSettings));
        Assert.Equal(settings.SettingsPage, OdeRows("Preferences")[0].SettingsPage);
    }

    /// The answer about installing Ode answers text about installing,
    /// downloading or updating Ode itself, never a bare word.
    [Theory]
    [InlineData("download ode", true)]
    [InlineData("install ode", true)]
    [InlineData("download", false)]
    [InlineData("install", false)]
    [InlineData("downloads", false)]
    public void TheInstallAnswerIsForOdeItself(string text, bool offered) {
        Assert.Equal(offered, OdeRows(text).Any(row => row.Answer?.Id == "install-ode"));
    }

    [Fact]
    public void OneOrdinaryWordAloneDoesNotRunACommandItOnlyBegins() {
        Assert.Equal(PaletteRowKind.Search, OdeRows("archive")[0].Kind);
        Assert.Equal(ShortcutCommand.ArchiveTab, OdeRows("archive tab")[0].Command);
        Assert.Equal(ShortcutCommand.Back, OdeRows("back")[0].Command);
    }

    /// A command that removes the person's tabs or data leads only when the
    /// text is its title or another of its names whole; on a partial match
    /// it shows below the search, and no other command steps into its place
    /// unless the text's words are that command's own.
    [Theory]
    [InlineData("close tab", "command", "closeTabOrWindow")]
    [InlineData("archive tab", "command", "archiveTab")]
    [InlineData("clear unpinned tabs", "command", "clearUnpinnedTabs")]
    [InlineData("unpin tab", "command", "toggleSelectedTabPinned")]
    [InlineData("archived tabs", "answer", "show-archive")]
    [InlineData("close this tab", "search", null)]
    [InlineData("clear cookies", "search", null)]
    public void ACommandThatRemovesTabsOrDataLeadsOnlyWhenNamedWhole(string text, string kind, string? target) {
        var rows = OdeRows(text);

        Assert.Equal((kind, target), (rows[0].Kind.Name, rows[0].Command?.Name ?? rows[0].Answer?.Id));
        Assert.All(ShortcutCommand.All.Where(command => command.LeadsOnlyByName), command => Assert.True(command.OffersInPalette));
    }

    [Fact]
    public void ALeadsAloneMarkMustBeOneWordThatNamesItsCard() {
        static AnswerCatalog Read(string marked) => AnswerCatalog.Read(new MemoryStream(Encoding.UTF8.GetBytes($$"""
            { "schemaVersion": 1, "helpBase": "https://odebrowser.com/guides/", "synonyms": [], "suggested": [], "cards": [
              { "id": "show-downloads", "status": "live", "kind": "task", "topic": "downloads", "title": "Show downloads",
                "questions": ["downloads list"], "aliases": ["Downloads"], "leadsAlone": [{{marked}}], "steps": ["Open it."],
                "help": "/downloads/#show-downloads" } ] }
            """)));

        Assert.Equal("show-downloads", Read("\"downloads\"").LeadingNames["Downloads"].Id);
        Assert.Throws<InvalidDataException>(() => Read("\"files\""));
        Assert.Throws<InvalidDataException>(() => Read("\"downloads list\""));
    }

    /// A former name alone, as Arc's Boost and Zap, puts the command it
    /// became right under the search, as "history" puts Show History there,
    /// and a question in the old words still finds the written answer.
    [Theory]
    [InlineData("boost", "boostSite", "Style This Site")]
    [InlineData("Boost", "boostSite", "Style This Site")]
    [InlineData("zap", "hideSiteParts", "Hide Parts of This Site")]
    public void AFormerNamePutsTheCommandItBecameUnderTheSearch(string text, string command, string title) {
        var rows = OdeRows(text);

        Assert.Equal(PaletteRowKind.Search, rows[0].Kind);
        Assert.Equal((PaletteRowKind.Command, command, title), (rows[1].Kind, rows[1].Command?.Name, rows[1].Title));
    }

    [Theory]
    [InlineData("how do i make a boost", "boost-site", "boostSite")]
    [InlineData("undo zap", "boost-unhide", "boostSite")]
    public void AQuestionInTheOldWordsFindsTheWrittenAnswer(string text, string answer, string command) {
        var row = Assert.Single(OdeRows(text), row => row.Answer?.Id == answer);
        Assert.Equal(command, row.Answer!.Action?.Command?.Name);
    }

    /// A former name matches from the start of a word, as a title does,
    /// never from inside one.
    [Theory]
    [InlineData("oost")]
    [InlineData("ost")]
    public void AFormerNameMatchesOnlyFromTheStartOfAWord(string text) =>
        Assert.DoesNotContain(OdeRows(text), row => row.Command == ShortcutCommand.BoostSite);

    [Fact]
    public void StyleThisSiteLeadsByItsName() {
        var first = OdeRows("style this site")[0];

        Assert.Equal((ShortcutCommand.BoostSite, "Style This Site"), (first.Command, first.Title));
    }

    /// The rows a palette with the app's commands and a few settings pages
    /// shows for `text`, after the dictionary answered for the word it asked
    /// about.
    private static List<PaletteRow> OdeRows(string text) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        PaletteCommand[] commands = [.. ShortcutCommand.All.Where(offered => offered.OffersInPalette)
            .Select(offered => new PaletteCommand(offered, offered.Title, offered.Section.Title))];
        PaletteSettingsPage[] pages = [new("general", "General", "Browsing and startup"), new("shortcuts", "Shortcuts", "Keyboard commands"),
            new("privacy", "Privacy & Permissions", "Site access and data history cookies")];
        var question = Asking(window, text) with { Commands = commands, SettingsPages = pages };
        var answer = device.Query(question);
        if (answer.DefinitionTerm is { } term) answer = device.Query(question with { Definition = new(term, "A dictionary entry.") });
        return [.. answer.Groups.SelectMany(group => group.Rows)];
    }

    #endregion
}
