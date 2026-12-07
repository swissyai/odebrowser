using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// A page's live state: what its engine shows reaches readers once per real
/// change and once per drain, a failure stays until the page moves on, and a
/// load the person asks for resolves by the core's address rules.
public sealed partial class BrowserContractsTests {
    /// A live page for the fixture tab of a saved session's first Space, on
    /// the default engine of `PageHost`.
    private static (OdeApp App, Engine Engine, RecordingEngine Binding, Guid Page, Guid Workspace, Guid Window, Guid Space, Guid Tab)
        LivePage() {
        var fixture = SavedSession();
        var session = fixture.Document["session"]!;
        var (app, engine, binding, workspace, window) = PageHost(session);
        var page = Guid.NewGuid();
        app.Send(new OpenPage(page, workspace, fixture.Space, fixture.Tab, window));
        app.Report(engine, new PageCreated(page));
        app.Drain();
        return (app, engine, binding, page, workspace, window, fixture.Space, fixture.Tab);
    }

    private static PageSnapshot Showing(string url, string title = "", bool isLoading = false) =>
        PageSnapshot.Blank with { Url = url, Title = title, IsLoading = isLoading };

    private static PageLiveState Live(IReadOnlyList<Change> changes) => Assert.IsType<PageChanged>(Assert.Single(changes)).Page.Live;

    /// The core judges a page's security from the facts its engine reports,
    /// the same way for every engine: plain HTTP is insecure except on this
    /// device's own host, a secure connection is secure until what it carried,
    /// a warning or its certificate says otherwise, and a malicious page
    /// outranks everything.
    [Theory]
    [InlineData("http://example.org/", false, false, false, false, PageMixedContent.None, false, false, "insecure")]
    [InlineData("http://localhost:8080/", false, false, false, false, PageMixedContent.None, false, false, "none")]
    [InlineData("http://app.localhost/", false, false, false, false, PageMixedContent.None, false, false, "none")]
    [InlineData("http://127.0.0.1:5000/", false, false, false, false, PageMixedContent.None, false, false, "none")]
    [InlineData("http://[::1]:5000/", false, false, false, false, PageMixedContent.None, false, false, "none")]
    [InlineData("data:text/html,hi", false, false, false, true, PageMixedContent.None, false, false, "insecure")]
    [InlineData("file:///tmp/page.html", false, false, false, false, PageMixedContent.None, false, false, "none")]
    [InlineData("https://example.org/", true, false, false, false, PageMixedContent.None, false, false, "none")]
    [InlineData("https://example.org/", true, true, false, false, PageMixedContent.None, false, false, "secure")]
    [InlineData("https://example.org/", true, true, false, true, PageMixedContent.None, false, false, "insecure")]
    [InlineData("https://example.org/", true, true, false, true, PageMixedContent.Displayed, false, false, "mixed_content")]
    [InlineData("https://example.org/", true, true, true, false, PageMixedContent.Ran, false, false, "certificate_error")]
    [InlineData("https://example.org/", true, true, false, false, PageMixedContent.None, false, true, "none")]
    [InlineData("https://example.org/", true, true, true, false, PageMixedContent.None, true, false, "dangerous")]
    public void APageSecurityIsJudgedFromWhatItsEngineKnows(string url, bool cryptographic, bool judged, bool certificateError,
        bool warns, PageMixedContent mixed, bool malicious, bool errorPage, string expected) {
        var facts = new PageSecurityFacts(cryptographic, judged, certificateError, warns, mixed, malicious, errorPage);

        Assert.Equal(PageSecurity.Named(expected), PageSecurity.Judging(facts, url));
    }

    [Fact]
    public void APagesStateReachesReadersOnlyWhenItChangesAndOncePerDrain() {
        var (app, engine, _, page, workspace, window, space, _) = LivePage();
        using var disposal = app;
        var other = Guid.NewGuid();
        app.Send(new OpenPage(other, workspace, space, null, window));

        // Reports between drains reach readers once, where the latest falls.
        app.Report(engine, new PageStateChanged(page, Showing("https://example.com/", isLoading: true)));
        app.Report(engine, new PageCreated(other));
        app.Report(engine, new PageStateChanged(page, Showing("https://example.com/", "Example")));
        var drained = app.Drain();
        Assert.Equal([other, page], drained.Select(change => Assert.IsType<PageChanged>(change).Page.Id));
        Assert.Equal(PageLiveState.Blank with { Url = "https://example.com/", Title = "Example", Security = PageSecurity.Insecure },
            Assert.IsType<PageChanged>(drained[^1]).Page.Live);

        // The same state again, or a report about a page that is gone, changes nothing.
        app.Report(engine, new PageStateChanged(page, Showing("https://example.com/", "Example")));
        app.Report(engine, new PageStateChanged(Guid.NewGuid(), Showing("https://stale.example/")));
        Assert.Empty(app.Drain());
    }

    [Fact]
    public void AFailureStaysUntilThePageMovesOnAndLetsItReturnToTheDocumentBehind() {
        var (app, engine, _, page, _, _, _, _) = LivePage();
        using var disposal = app;
        app.Report(engine, new PageStateChanged(page, Showing("https://example.com/", "Example")));
        app.Drain();
        var failure = new PageFailure(NavigationError.CannotFindServer, "https://missing.example/", ReplacedDocument: false,
            "NSURLErrorDomain", -1003);

        // A failure over the document the page still shows lets it go back there.
        app.Report(engine, new NavigationFailed(page, failure));
        var failed = Live(app.Drain());
        Assert.Equal((failure, true, "https://missing.example/"), (failed.Failure, failed.CanGoBack, failed.Address));

        // An engine retrying on its own keeps showing the failure; leaving it ends it.
        app.Report(engine, new NavigationStarted(page, "https://missing.example/", SameDocument: false));
        Assert.Empty(app.Drain());
        var left = Live(app.Send(new LeavePageFailure(page)));
        Assert.Equal((null, false), (left.Failure, left.CanGoBack));
        Assert.Empty(app.Send(new LeavePageFailure(page)));

        // A committed error page replaced the document, so going back is the engine's.
        app.Report(engine, new NavigationFailed(page, failure with { ReplacedDocument = true }));
        Assert.False(Live(app.Drain()).CanGoBack);
        app.Report(engine, new NavigationCommitted(page, "https://example.org/", SameDocument: false));
        Assert.Null(Live(app.Drain()).Failure);
        Assert.Equal(new UnknownPage(Guid.Empty), Refusal(app, new LeavePageFailure(Guid.Empty)));
    }

    [Fact]
    public void NavigateResolvesInputByTheSpacesRulesAndAsksTheEngineToLoadIt() {
        var (app, engine, binding, page, _, _, _, _) = LivePage();
        using var disposal = app;
        app.Report(engine, new NavigationFailed(page, new PageFailure(NavigationError.Offline, "https://offline.example/",
            ReplacedDocument: false, "NSURLErrorDomain", -1009)));
        app.Drain();

        // Words are the Space's search, and the page shows where it is heading at once.
        var duckDuckGo = SearchCatalog.Starting(language: null, region: null).Resolving(BuiltInSearchProvider.DuckDuckGo);
        var search = duckDuckGo.Search("crest browser");
        var heading = Live(app.Send(new Navigate(page, "  crest browser ")));
        Assert.Equal((search, null, search), (heading.PendingUrl, heading.Failure, heading.Address));
        Assert.Equal(new LoadPage(page, search), binding.Commands[^1]);

        // A host is an address, and an engine without internal pages searches for one.
        app.Send(new Navigate(page, "example.org/path"));
        Assert.Equal(new LoadPage(page, "https://example.org/path"), binding.Commands[^1]);
        app.Send(new Navigate(page, "chrome://flags"));
        Assert.Equal(new LoadPage(page, duckDuckGo.Search("chrome://flags")), binding.Commands[^1]);
        app.Send(new Navigate(page, "about:blank#start"));
        Assert.Equal(new LoadPage(page, "about:blank#start"), binding.Commands[^1]);

        // Blank input, and what no page can load, are refused.
        var issued = binding.Commands.Count;
        Assert.Equal(new UnsupportedAddress(" "), Refusal(app, new Navigate(page, " ")));
        var endless = new string('a', 4097);
        Assert.Equal(new UnsupportedAddress(endless), Refusal(app, new Navigate(page, endless)));
        Assert.Equal(new UnknownPage(Guid.Empty), Refusal(app, new Navigate(Guid.Empty, "example.org")));
        Assert.Equal(issued, binding.Commands.Count);

        // A page its engine lost holds nothing to load into.
        app.Report(engine, new PageClosed(page, RestoreState: null));
        Assert.Equal(new PageNotLoadable(page), Refusal(app, new Navigate(page, "example.org")));
    }

    [Fact]
    public void ASavedTabReturnsHomeWhenItOrItsPageHasLeftIt() {
        var (app, engine, _, page, workspace, window, space, tab) = LivePage();
        using var disposal = app;
        bool Returns() => app.Query(new CanReturnToSavedAddress(workspace, window, space, tab)).ChangesPage;

        // The fixture's saved tab shows another page than the one it was saved at.
        Assert.True(Returns());
        app.Send(new ReturnToSavedAddress(workspace, space, tab));
        Assert.False(Returns());

        // Its page heading within the saved page is still home; heading elsewhere is not.
        app.Report(engine, new PageStateChanged(page, PageSnapshot.Blank with { PendingUrl = "https://example.com/#top" }));
        app.Drain();
        Assert.False(Returns());
        app.Report(engine, new PageStateChanged(page, PageSnapshot.Blank with { PendingUrl = "https://elsewhere.example/" }));
        app.Drain();
        Assert.True(Returns());
        Assert.False(app.Query(new CanReturnToSavedAddress(workspace, window, space, Guid.NewGuid())).ChangesPage);
    }

    [Fact]
    public void NavigateLoadsInternalPagesOnlyOnAnEngineThatShowsThemAndNeverInALockedSpace() {
        var session = SavedSession().Document["session"]!;
        var space = SpaceId(session["spaces"]![0]!);
        using var app = new OdeApp();
        var binding = new RecordingEngine();
        var engine = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium,
            [.. EngineCapability.Required, EngineCapability.InternalPages], IsDefault: true), binding.Run);
        var workspace = TestWorkspaces.Open(app, session);
        var authority = app.Workspace(workspace);
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        var page = Guid.NewGuid();
        app.Send(new OpenPage(page, workspace, space, null, window));
        app.Report(engine, new PageCreated(page));

        app.Send(new Navigate(page, "chrome://flags"));
        Assert.Equal(new LoadPage(page, "chrome://flags"), binding.Commands[^1]);

        // The Space asks for authentication from now on, and this process
        // holds no grant for it.
        app.Send(new SetSpaceAccess(workspace, space, SpaceAccessPolicy.DeviceOwnerAuthentication));
        Assert.Equal(new SpaceLocked(space), Refusal(app, new Navigate(page, "example.org")));
    }

    /// A site typed without a scheme that https can't reach loads over http,
    /// once. An address typed with https://, one Ode holds, and a failure
    /// http can't fix all stay failures.
    [Fact]
    public void OnlyASiteTypedWithoutASchemeFallsBackToHttp() {
        var (app, engine, binding, page, _, window, _, _) = LivePage();
        using var disposal = app;
        PageFailure Unreachable(string url) => new(NavigationError.SecureConnectionFailed, url, ReplacedDocument: true, "net", -113);

        // The palette opens the address its row resolved, then records the pick.
        app.Send(new LoadAddress(page, "https://httpforever.org"));
        app.Send(new RecordPaletteChoice(window, "httpforever.org", PaletteRow.Of(PaletteRowKind.OpenAddress, "Open httpforever.org",
            "https://httpforever.org", address: "https://httpforever.org", httpFallback: "http://httpforever.org")));
        app.Drain();
        app.Report(engine, new NavigationFailed(page, Unreachable("https://httpforever.org/")));
        Assert.Equal(new LoadPage(page, "http://httpforever.org"), binding.Commands[^1]);
        app.Drain();

        // A history row, or the address row of a site the Space knows, opens
        // an address Ode holds, even after the site was typed without a scheme.
        foreach (var held in new[] {
            PaletteRow.Of(PaletteRowKind.History, "Example", "https://example.org", address: "https://example.org"),
            PaletteRow.Of(PaletteRowKind.OpenAddress, "Open example.org", "https://example.org", address: "https://example.org") }) {
            app.Send(new LoadAddress(page, "https://example.org"));
            app.Send(new RecordPaletteChoice(window, "example.org", held));
            var opened = binding.Commands.Count;
            app.Drain();
            app.Report(engine, new NavigationFailed(page, Unreachable("https://example.org/")));
            Assert.Equal(opened, binding.Commands.Count);
            Assert.NotNull(Live(app.Drain()).Failure);
        }

        app.Send(new Navigate(page, "httpforever.com"));
        Assert.Equal(new LoadPage(page, "https://httpforever.com"), binding.Commands[^1]);
        app.Report(engine, new NavigationFailed(page, Unreachable("https://httpforever.com/")));
        Assert.Equal(new LoadPage(page, "http://httpforever.com"), binding.Commands[^1]);
        app.Drain();

        // Each fallback is taken once.
        app.Report(engine, new NavigationFailed(page, Unreachable("https://httpforever.com/")));
        Assert.NotNull(Live(app.Drain()).Failure);

        foreach (var load in new PageIntent[] { new Navigate(page, "https://example.org"), new LoadAddress(page, "https://example.net") }) {
            app.Send(load);
            var loaded = binding.Commands.Count;
            app.Drain();
            app.Report(engine, new NavigationFailed(page, Unreachable(((LoadPage)binding.Commands[^1]).Url)));
            Assert.Equal(loaded, binding.Commands.Count);
            Assert.NotNull(Live(app.Drain()).Failure);
        }

        app.Send(new Navigate(page, "nowhere.example"));
        app.Drain();
        app.Report(engine, new NavigationFailed(page,
            new PageFailure(NavigationError.CannotFindServer, "https://nowhere.example/", ReplacedDocument: true, "net", -105)));
        Assert.Equal(new LoadPage(page, "https://nowhere.example"), binding.Commands[^1]);
    }

    /// A fallback belongs to the load that typed its site: a later load in
    /// the same page, such as the same site typed with https://, or a new
    /// document, ends it, and another page's typed load keeps its own.
    [Fact]
    public void AnHttpFallbackBelongsToItsOwnPagesTypedLoad() {
        var (app, engine, binding, page, workspace, window, space, _) = LivePage();
        using var disposal = app;
        PageFailure Unreachable(string url) => new(NavigationError.SecureConnectionFailed, url, ReplacedDocument: true, "net", -113);

        app.Send(new Navigate(page, "example.org"));
        app.Send(new Navigate(page, "https://example.org"));
        var loaded = binding.Commands.Count;
        app.Drain();
        app.Report(engine, new NavigationFailed(page, Unreachable("https://example.org/")));
        Assert.Equal(loaded, binding.Commands.Count);
        Assert.NotNull(Live(app.Drain()).Failure);

        app.Send(new Navigate(page, "example.org"));
        app.Report(engine, new NavigationCommitted(page, "https://example.org/", SameDocument: false));
        loaded = binding.Commands.Count;
        app.Drain();
        app.Report(engine, new NavigationFailed(page, Unreachable("https://example.org/")));
        Assert.Equal(loaded, binding.Commands.Count);
        app.Drain();

        var other = Guid.NewGuid();
        app.Send(new OpenPage(other, workspace, space, null, window));
        app.Report(engine, new PageCreated(other));
        app.Send(new Navigate(page, "example.org"));
        app.Send(new Navigate(other, "example.org"));
        app.Drain();
        app.Report(engine, new NavigationFailed(page, Unreachable("https://example.org/")));
        Assert.Equal(new LoadPage(page, "http://example.org"), binding.Commands[^1]);
        app.Report(engine, new NavigationFailed(other, Unreachable("https://example.org/")));
        Assert.Equal(new LoadPage(other, "http://example.org"), binding.Commands[^1]);
    }
}
