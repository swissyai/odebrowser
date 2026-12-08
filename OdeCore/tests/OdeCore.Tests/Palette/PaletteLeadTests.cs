using OdeCore.Contracts;

using Xunit;

namespace OdeCore.Tests;

/// What leads the palette over a search: a word that spells a settings page
/// leads with the page, while a command leads only once the text spells most
/// of its title or names it in words, and then over a written answer about
/// it; an everyday search keeps Return on the search; and a site search
/// entered with nothing typed still opens the site.
public sealed partial class BrowserContractsTests {
    [Fact]
    public void ASettingsPageOutranksASearchWhileACommandNeedsMostOfItsTitle() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        PaletteSettingsPage[] pages = [new("agents", "Agents", "Coding agents and scripts"), new("engines", "Engines", "Default engine")];
        // Titles no written answer names, so only the title rule can lead.
        PaletteCommand[] commands = [new(ShortcutCommand.ReloadPage, "Fold Paper Crane", "Everyday Use"),
            new(ShortcutCommand.ZoomIn, "Zoom In", "Page")];
        PaletteRow First(string text) => device.Query(Asking(window, text) with { SettingsPages = pages, Commands = commands }).Groups[0].Rows[0];

        Assert.Equal((PaletteRowKind.SettingsPage, "agents"), (First("agents").Kind, First("agents").SettingsPage));
        Assert.Equal((PaletteRowKind.SettingsPage, "engines"), (First("engi").Kind, First("engi").SettingsPage));
        Assert.Equal(ShortcutCommand.ReloadPage, First("fold paper").Command);
        Assert.Equal(PaletteRowKind.Search, First("fold").Kind);
        Assert.Equal(PaletteRowKind.Search, First("zoom").Kind);
        Assert.Equal(PaletteRowKind.Search, First("ag").Kind);
    }

    /// Each command a person might type, with the kind of row Return runs and
    /// the command it runs, directly or through an answer's "Do it": a command
    /// whose title the text names leads, though one that closes or clears
    /// only when named whole, so "close this window" searches; text that
    /// names no title leaves the search, with any answer about it below.
    [Theory]
    [InlineData("new private window", "command", "newPrivateWindow")]
    [InlineData("pin tab", "command", "toggleSelectedTabPinned")]
    [InlineData("reopen closed tab", "command", "reopenClosedTab")]
    [InlineData("close this window", "search", null)]
    [InlineData("close window", "command", "closeWindow")]
    [InlineData("duplicate tab", "command", "duplicateTab")]
    [InlineData("zoom in", "command", "zoomIn")]
    [InlineData("copy url", "answer", "copyPageLink")]
    [InlineData("split view with github", "search", null)]
    [InlineData("go back", "answer", "back")]
    [InlineData("toggle sidebar", "answer", "toggleSidebar")]
    [InlineData("clear browsing history", "search", null)]
    [InlineData("mute this tab", "search", null)]
    [InlineData("bookmark this page", "answer", null)]
    [InlineData("close all other tabs", "search", null)]
    [InlineData("open new tab", "search", null)]
    [InlineData("unmute all tabs", "search", null)]
    [InlineData("split window", "command", "splitWithNextTab")]
    [InlineData("split view", "command", "splitWithNextTab")]
    [InlineData("split tab", "command", "splitWithNextTab")]
    [InlineData("undo split", "command", "separateSplitTabs")]
    [InlineData("undo split window", "command", "separateSplitTabs")]
    [InlineData("unsplit", "command", "separateSplitTabs")]
    [InlineData("split windows", "search", null)]
    [InlineData("split window vw bus", "search", null)]
    [InlineData("split windows macos", "search", null)]
    [InlineData("boost", "search", null)]
    public void ACommandTheTextNamesLeadsOverAWrittenAnswerAboutIt(string text, string kind, string? command) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        PaletteCommand[] commands = [.. ShortcutCommand.All.Where(offered => offered.OffersInPalette)
            .Select(offered => new PaletteCommand(offered, offered.Title, offered.Section.Title))];

        var first = device.Query(Asking(window, text) with { Commands = commands }).Groups[0].Rows[0];

        Assert.Equal((kind, command), (first.Kind.Name, (first.Command ?? first.Answer?.Action?.Command)?.Name));
    }

    /// Everyday searches whose words a written answer shares, or nearly
    /// shares, keep Return on the search.
    [Theory]
    [InlineData("cup of coffee near me")]
    [InlineData("coffee near me")]
    [InlineData("tear off")]
    [InlineData("pizza near me")]
    public void AnEverydaySearchKeepsReturnOnTheSearch(string text) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        PaletteCommand[] commands = [.. ShortcutCommand.All.Where(offered => offered.OffersInPalette)
            .Select(offered => new PaletteCommand(offered, offered.Title, offered.Section.Title))];

        var first = device.Query(Asking(window, text) with { Commands = commands }).Groups[0].Rows[0];

        Assert.Equal(PaletteRowKind.Search, first.Kind);
    }

    [Fact]
    public void ASiteSearchWithNothingTypedOpensTheSite() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        var spotify = device.Authority.SearchCatalog.Resolving(BuiltInSearchProvider.Spotify);

        var row = Assert.Single(Assert.Single(device.Query(Asking(window, "") with { Provider = spotify }).Groups).Rows);

        Assert.Equal((PaletteRowKind.OpenAddress, "https://open.spotify.com/", "Open Spotify"), (row.Kind, row.Address, row.Title));
    }
}
