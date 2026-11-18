using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// How the palette uses the written answers: a question plainly about the
/// browser leads with its answer, whose row carries the card and what "Do it"
/// runs; an answer to other text shows right below the search, so Return
/// still searches; an address, a site's name, or a question about something
/// else that shares a word or two with an answer searches; and "help" or
/// "ode" and Tab, or "?" and a space, narrow the palette to Ode Help, which
/// lists only answers.
public sealed partial class BrowserContractsTests {
    [Fact]
    public void AQuestionLeadsThePaletteWithItsAnswer() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);

        var asked = device.Query(Asking(window, "how do I split view"));
        var lead = asked.Groups[0].Rows[0];
        Assert.Equal((PaletteSection.TopHit, PaletteRowKind.Answer, "split-view-create"), (asked.Groups[0].Section, lead.Kind, lead.Answer?.Id));
        Assert.Equal(PaletteReason.Answers, lead.Reason);
        Assert.Contains(asked.Groups.SelectMany(group => group.Rows), row => row.Kind == PaletteRowKind.Search);

        Assert.Equal(ShortcutCommand.ReopenClosedTab, device.Query(Asking(window, "undo close tab")).Groups[0].Rows[0].Answer?.Action?.Command);

        foreach (var text in new[] { "github", "taylor swift", "example.org" })
            Assert.DoesNotContain(device.Query(Asking(window, text)).Groups.SelectMany(group => group.Rows), row => row.Kind == PaletteRowKind.Answer);
    }

    /// An answer to text that is not plainly about the browser, as one
    /// ordinary word alone or an everyday question, shows as the row right
    /// below the search, the first of the cards, so Return still searches
    /// and the answer is one row away; the search is never replaced.
    [Theory]
    [InlineData("settings", "open-settings")]
    [InlineData("sleep", "unload-tab")]
    [InlineData("how much sleep do i need", "sleeping-tabs")]
    [InlineData("how do i do split view?", "split-view-create")]
    [InlineData("where did my closed tabs go", "show-archive")]
    public void AnAnswerThatDoesNotLeadShowsBelowTheSearch(string text, string card) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);

        var groups = device.Query(Asking(window, text)).Groups;
        var rows = groups.SelectMany(group => group.Rows).ToList();

        Assert.Equal(PaletteRowKind.Search, rows[0].Kind);
        Assert.Equal((PaletteRowKind.Answer, card), (rows[1].Kind, rows[1].Answer?.Id));
        Assert.Contains(groups, group => group.Section == PaletteSection.Card && group.Rows.Contains(rows[1]));
        Assert.DoesNotContain(groups, group => group.Section == PaletteSection.TopHit);
    }

    /// A row that leads, as a command the text names, keeps its place, and
    /// the answer about it, which could only have led in its place, does not
    /// show below the search.
    [Fact]
    public void AnAnswerDoesNotShowBelowARowThatLeads() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        PaletteCommand[] commands = [.. ShortcutCommand.All.Where(offered => offered.OffersInPalette)
            .Select(offered => new PaletteCommand(offered, offered.Title, offered.Section.Title))];

        var rows = device.Query(Asking(window, "pin tab") with { Commands = commands }).Groups.SelectMany(group => group.Rows).ToList();

        Assert.Equal(PaletteRowKind.Command, rows[0].Kind);
        Assert.DoesNotContain(rows, row => row.Kind == PaletteRowKind.Answer);
        Assert.NotNull(AnswerCatalog.Shipped.Index.Match("pin tab"));
    }

    [Theory]
    [InlineData("get started")]
    [InlineData("getting started")]
    public void AGettingStartedRequestLeadsWithTheAvailableGuideAction(string text) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);
        var lead = device.Query(Asking(window, text)).Groups[0].Rows[0];
        Assert.Equal(PaletteRowKind.Answer, lead.Kind);
        Assert.Equal("getting-started", lead.Answer?.Action?.ApplicationAction);
    }

    [Theory]
    [InlineData("explain the difference between tcp and udp")]
    [InlineData("what time is it in tokyo right now")]
    [InlineData("how long should I boil an egg")]
    [InlineData("what's the population of switzerland")]
    [InlineData("what are the side effects of ibuprofen")]
    [InlineData("python sort dict by value")]
    public void AQuestionAboutSomethingElseSearchesThoughAnAnswerSharesAWordWithIt(string text) {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);

        var asked = device.Query(Asking(window, text));

        Assert.DoesNotContain(asked.Groups, group => group.Section == PaletteSection.TopHit);
        Assert.Equal(PaletteRowKind.Search, asked.Groups[0].Rows[0].Kind);
    }

    [Fact]
    public void HelpOrOdeAndTabOrAQuestionMarkNarrowThePaletteToAnswers() {
        var (session, space) = PaletteSession([]);
        using var device = new TestDevice(session);
        var window = device.Open(space);

        Assert.Equal(PaletteScope.Help, device.Query(Asking(window, "help")).OfferedScope);
        Assert.Equal(PaletteScope.Help, device.Query(Asking(window, "Ode")).OfferedScope);
        Assert.Null(device.Query(Asking(window, "helpful")).OfferedScope);
        var entered = device.Query(Asking(window, "? pin a tab"));
        Assert.Equal((PaletteScope.Help, "pin a tab"), (entered.Entry?.Scope, entered.Entry?.Text));

        var scoped = device.Query(Asking(window, "split view") with { Scope = PaletteScope.Help });
        var rows = Assert.Single(scoped.Groups).Rows;
        Assert.All(rows, row => Assert.Equal(PaletteRowKind.Answer, row.Kind));
        Assert.Equal("split-view-create", rows[0].Answer?.Id);
        Assert.InRange(rows.Count, 2, PaletteSection.Answer.ScopedLimit);
        var resting = device.Query(Asking(window, "") with { Scope = PaletteScope.Help });
        Assert.Equal("open-command-bar", Assert.Single(resting.Groups).Rows[0].Answer?.Id);
    }
}
