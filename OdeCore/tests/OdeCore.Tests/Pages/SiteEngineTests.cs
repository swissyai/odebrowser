using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// Which engine a site's pages open on: the device store keeps the choices
/// made in the persistent session, every other Space's choices live in
/// memory, and a tab's page opens on the engine chosen for its site.
public sealed partial class BrowserContractsTests {
    [Fact]
    public void DefaultEngineAndEditableRulesRouteFuturePagesWithoutStartingOrMovingOtherPages() {
        using var app = new OdeApp();
        var chromium = new RecordingEngine();
        var webKit = new RecordingEngine();
        app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, [.. EngineCapability.Required, EngineCapability.Extensions], true), chromium.Run);
        app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, false), webKit.Run);
        var workspace = TestWorkspaces.Open(app, SavedSession().Document["session"]!);
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, false, null, null, [], true));
        var space = app.Workspace(workspace).Current.Spaces.First();
        var tab = space.Tabs.First(tab => tab.Url is not null);
        var origin = Origin(tab)!;
        var changed = app.Send(new SelectDefaultEngine(EngineKind.WebKit));
        Assert.Equal(EngineKind.WebKit, Assert.Single(changed.OfType<EnginesChanged>()).Roster.Engines.Single(engine => engine.IsDefault).Kind);
        Assert.Equal(EngineKind.WebKit, Assert.Single(changed.OfType<EnginePreferencesChanged>()).Preferences.DefaultEngine);
        Assert.Contains(EngineCapability.Extensions, Assert.Single(changed.OfType<EnginesChanged>()).Roster.Offered);
        Assert.Empty(chromium.Commands);
        Assert.Empty(webKit.Commands);
        var first = Guid.NewGuid();
        app.Send(new OpenPage(first, workspace, space.Id, tab.Id, window));
        Assert.Equal(EngineKind.WebKit, CreatedOn(first, chromium, webKit));

        app.Send(new EditEngineRule(null, origin, EngineKind.Chromium));
        Assert.Equal([new SiteEngineRule(origin, EngineKind.Chromium)], PersonalRules(app));
        Assert.DoesNotContain(webKit.Commands, command => command is ClosePage);
        app.Send(new ReleasePage(first, false));
        var second = Guid.NewGuid();
        app.Send(new OpenPage(second, workspace, space.Id, tab.Id, window));
        Assert.Equal(EngineKind.Chromium, CreatedOn(second, chromium, webKit));
        var other = new SiteOrigin("https", "edited.example", 443);
        app.Send(new EditEngineRule(origin, other, EngineKind.WebKit));
        Assert.Equal([new SiteEngineRule(other, EngineKind.WebKit)], PersonalRules(app));
        Assert.DoesNotContain(chromium.Commands, command => command is ClosePage);
        app.Send(new ForgetEngineRule(other));
        Assert.Empty(PersonalRules(app));
        app.Send(new ReleasePage(second, false));
        var third = Guid.NewGuid();
        app.Send(new OpenPage(third, workspace, space.Id, tab.Id, window));
        Assert.Equal(EngineKind.WebKit, CreatedOn(third, chromium, webKit));
        app.Send(new SelectDefaultEngine(null));
        Assert.Null(app.Query(new GetEnginePreferences()).DefaultEngine);
        Assert.DoesNotContain(webKit.Commands, command => command is ClosePage closing && closing.PageId == third);

        var privateWorkspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, null)));
        var privateSpace = app.Workspace(privateWorkspace).Current.Spaces[0];
        app.Send(new ChooseSiteEngine(privateSpace.Id, origin, EngineKind.WebKit));
        Assert.Empty(PersonalRules(app));
    }

    [Fact]
    public void AnEnginePreferenceSurvivesRelaunchAndAnUnavailableEngineWithoutStartingIt() {
        using var directory = new StorageDirectory();
        var origin = new SiteOrigin("https", "kept.example", 443);
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, true), _ => { });
            app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, false), _ => { });
            app.Send(new SelectDefaultEngine(EngineKind.WebKit));
            app.Send(new EditEngineRule(null, origin, EngineKind.Chromium));
        }
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            var commands = new List<EngineCommand>();
            // The preference can be available before the composition default registers.
            app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, false), commands.Add);
            app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, true), commands.Add);
            Assert.Equal(EngineKind.WebKit, app.Query(new GetEnginePreferences()).DefaultEngine);
            Assert.Equal([new SiteEngineRule(origin, EngineKind.Chromium)], PersonalRules(app));
            Assert.Equal(EngineKind.WebKit, app.Drain().OfType<EnginesChanged>().Last().Roster.Engines.Single(engine => engine.IsDefault).Kind);
            Assert.Empty(commands);
        }
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, true), _ => { });
            Assert.Equal(EngineKind.Chromium, app.Drain().OfType<EnginesChanged>().Last().Roster.Engines.Single(engine => engine.IsDefault).Kind);
            Assert.Equal(EngineKind.WebKit, app.Query(new GetEnginePreferences()).DefaultEngine);
        }
    }

    /// Web call sites open on Chromium: their rules are seeded once Chromium
    /// registers, as ordinary rules the person sees and can remove, never
    /// over a rule the person made, never on a device without Chromium, and
    /// never again once removed.
    [Fact]
    public void CallSitesOpenOnChromiumOnceItRegistersUnlessThePersonChoseOrRemovedTheirRule() {
        var meet = new SiteOrigin("https", "meet.google.com", 443);
        var teamsLive = new SiteOrigin("https", "teams.live.com", 443);
        SiteEngineRule[] seeded = [.. Device.CallSiteRules];
        Assert.Equal(["https://meet.google.com", "https://teams.microsoft.com", "https://teams.live.com", "https://app.slack.com"],
            seeded.Select(rule => rule.Origin.DisplayName));
        Assert.All(seeded, rule => Assert.Equal(EngineKind.Chromium, rule.Engine));

        // A device with WebKit alone seeds nothing.
        using (var webKitOnly = new OdeApp(new AppConfiguration(null, DevicePlatform.Mobile))) {
            webKitOnly.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, true), _ => { });
            Assert.Empty(webKitOnly.Query(new GetEnginePreferences()).Rules);
        }

        using var directory = new StorageDirectory();
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, false), _ => { });
            app.Send(new EditEngineRule(null, meet, EngineKind.WebKit));
            app.Drain();

            // Chromium's registration seeds the sites without a rule, keeps the person's, and publishes the rules once.
            app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, true), _ => { });
            var rules = app.Query(new GetEnginePreferences()).Rules;
            Assert.Equal([new SiteEngineRule(meet, EngineKind.WebKit), .. seeded.Where(rule => rule.Origin != meet)], rules);
            Assert.Equal(rules, Assert.Single(app.Drain().OfType<EnginePreferencesChanged>()).Preferences.Rules);
            app.Send(new ForgetEngineRule(teamsLive));
        }
        {
            // A later launch adds nothing back.
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, true), _ => { });
            Assert.Equal([new SiteEngineRule(meet, EngineKind.WebKit), .. seeded.Where(rule => rule.Origin != meet && rule.Origin != teamsLive)],
                app.Query(new GetEnginePreferences()).Rules);
            Assert.DoesNotContain(app.Drain(), change => change is EnginePreferencesChanged);
        }
    }

    /// The rules the person made: every kept rule but the seeded call site rules.
    private static IReadOnlyList<SiteEngineRule> PersonalRules(OdeApp app) =>
        [.. app.Query(new GetEnginePreferences()).Rules.Except(Device.CallSiteRules)];

    private static SiteOrigin? Origin(TabState tab) => tab.Url is { } url ? new WebAddress(url).Origin : null;

    /// The engine of the `CreatePage` that opened `page`, by the binding that ran it.
    private static EngineKind CreatedOn(Guid page, RecordingEngine chromium, RecordingEngine webKit) =>
        chromium.Commands.OfType<CreatePage>().Any(command => command.PageId == page) ? EngineKind.Chromium
        : webKit.Commands.OfType<CreatePage>().Any(command => command.PageId == page) ? EngineKind.WebKit
        : throw new InvalidOperationException("No engine created the page.");

    [Fact]
    public void AnEngineOffersItsFeaturesAsTheDefaultOrWhileAPageIsOpenOnIt() {
        var session = SavedSession();
        var (app, _, _, workspace, window) = PageHost(session.Document["session"]!);
        using var disposal = app;
        IReadOnlyList<Change> Offering(IReadOnlyList<Change> changes) => [.. changes.Where(change => change is EnginesChanged or ShortcutsChanged)];
        bool OffersReader(IReadOnlyList<Change> changes) =>
            Assert.Single(changes.OfType<EnginesChanged>()).Roster.Offered.Contains(EngineCapability.Reader)
            && Assert.Single(changes.OfType<ShortcutsChanged>()).Bindings.Any(binding => binding.Command == ShortcutCommand.ToggleReaderMode);

        // PageHost's default WebKit lacks Reader, so a registered engine with it that no page uses adds nothing.
        var chromium = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, [.. EngineCapability.Required, EngineCapability.Reader],
            IsDefault: false), _ => { });
        var registered = Assert.Single(app.Drain().OfType<EnginesChanged>()).Roster;
        Assert.Equal([EngineKind.Chromium, EngineKind.WebKit], registered.Engines.Select(engine => engine.Kind));
        Assert.Equal(EngineCapability.Required, registered.Offered);

        // Its first page offers what it supports, and its last page going takes that back.
        var tab = app.Workspace(workspace).Current.Spaces.Single(space => space.Id == session.Space).Tabs.Single(held => held.Id == session.Tab);
        var site = new WebAddress(tab.Url!).Origin!;
        app.Send(new ChooseSiteEngine(session.Space, site, EngineKind.Chromium));
        var page = Guid.NewGuid();
        var opened = Offering(app.Send(new OpenPage(page, workspace, session.Space, session.Tab, window)));
        Assert.True(OffersReader(opened));
        app.Report(chromium, new PageCreated(page));
        Assert.False(OffersReader(Offering(app.Send(new ReleasePage(page, KeepsState: false)))));
    }

    [Fact]
    public void EveryEngineButTheDefaultBadgesItsPagesOnceMoreThanOneIsRegistered() {
        using var app = new OdeApp();
        Assert.Empty(EngineRoster.Unregistered.Badged);

        // One engine badges nothing: every page runs on it.
        app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: true), _ => { });
        Assert.Empty(Assert.Single(app.Drain().OfType<EnginesChanged>()).Roster.Badged);

        // A second engine badges its own pages, whichever engine is the default.
        var chromium = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: false),
            _ => { });
        Assert.Equal([EngineKind.Chromium], Assert.Single(app.Drain().OfType<EnginesChanged>()).Roster.Badged);

        // Once it goes, the default's pages stay unbadged.
        app.UnregisterEngine(chromium);
        Assert.Empty(Assert.Single(app.Drain().OfType<EnginesChanged>()).Roster.Badged);
    }

    [Fact]
    public void APageAnotherPageOpensRunsOnItsOpenersEngineWhateverItsSiteAndOnlyThePersonMovesIt() {
        var session = TwoSpaceSession();
        var (space, profile) = (SpaceId(session["spaces"]![0]!), ProfileId(session["spaces"]![0]!));
        using var app = new OdeApp();
        var (chromiumBinding, webKitBinding) = (new RecordingEngine(), new RecordingEngine());
        var chromium = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: true),
            chromiumBinding.Run);
        var webKit = app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: false),
            webKitBinding.Run);
        var workspace = TestWorkspaces.Open(app, session);
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        const string signIn = "https://accounts.example/sign-in";
        app.Send(new ChooseSiteEngine(space, new WebAddress("https://video.example/").Origin!, EngineKind.WebKit));
        app.Send(new ChooseSiteEngine(space, new WebAddress(signIn).Origin!, EngineKind.Chromium));
        var (_, opener) = LiveTab(app, webKit, workspace, window, space, "https://video.example/login");
        Assert.Equal(EngineKind.WebKit, CreatedOn(opener, chromiumBinding, webKitBinding));

        // A tab, Peek or window the page opens runs on WebKit, though the site it heads to chose Chromium.
        var tab = Guid.NewGuid();
        app.Send(new OpenTab(workspace, window, space, tab, new TabContent(signIn, View: null, Title: null), TabPlacement.Current,
            AfterTabId: null, Shows: true));
        var opened = Guid.NewGuid();
        app.Send(new OpenPage(opened, workspace, space, tab, window, OpenerPageId: opener));
        var peek = Guid.NewGuid();
        app.Send(new OpenPage(peek, workspace, space, null, window, TransientPresentation.Peek, OpenerPageId: opener));
        app.Report(webKit, new PageOffered(Guid.NewGuid(), profile, opener, WindowId: null, SpaceId: null, signIn, Foreground: true));
        var offered = Assert.Single(app.Drain().OfType<OfferedPageAdopted>()).PageId;
        Assert.All(new[] { opened, peek }, page => Assert.Equal(EngineKind.WebKit, CreatedOn(page, chromiumBinding, webKitBinding)));
        Assert.Equal(offered, Assert.IsType<AdoptOfferedPage>(webKitBinding.Commands[^1]).PageId);
        Assert.DoesNotContain(chromiumBinding.Commands, command => command is AdoptOfferedPage);

        // Its own navigations keep it there; an address the person asks for follows the site's choice.
        app.Report(webKit, new PageCreated(opened));
        app.Report(webKit, new NavigationStarted(opened, signIn, SameDocument: false));
        Assert.DoesNotContain(chromiumBinding.Commands, command => command is CreatePage creation && creation.PageId == opened);
        app.Send(new Navigate(opened, signIn));
        Assert.Equal(new CheckBeforeUnload(opened), webKitBinding.Commands[^1]);
        app.Report(webKit, new BeforeUnloadAnswered(opened, Proceeds: true));
        Assert.Equal(new ClosePage(opened, KeepsState: true), webKitBinding.Commands[^1]);
        Assert.Equal(opened, Assert.IsType<CreatePage>(chromiumBinding.Commands[^1]).PageId);

        // A page the person opens follows the site's choice, as does one whose opener the core no longer hosts.
        var (typed, orphaned) = (Guid.NewGuid(), Guid.NewGuid());
        app.Send(new OpenPage(typed, workspace, space, null, window, TransientPresentation.QuickWindow));
        app.Send(new ReleasePage(peek, KeepsState: false));
        app.Send(new OpenPage(orphaned, workspace, space, null, window, TransientPresentation.Peek, OpenerPageId: peek));
        Assert.All(new[] { typed, orphaned }, page => Assert.Equal(EngineKind.Chromium, CreatedOn(page, chromiumBinding, webKitBinding)));
    }

    [Fact]
    public void ATabsPageOpensOnTheEngineChosenForItsSiteAndOnlyThePersistentSessionsChoicesAreKept() {
        using var directory = new StorageDirectory();
        Guid spaceId, chosenTab, otherTab;
        SiteOrigin site;
        {
            var (app, workspace, _) = DeviceApp(directory);
            using var disposal = app;
            var (chromium, webKit) = (new RecordingEngine(), new RecordingEngine());
            var chromiumEngine = app.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: true),
                chromium.Run);
            app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: false), webKit.Run);
            spaceId = app.Workspace(workspace).Current.Spaces.First(space => space.Settings.AccessPolicy == SpaceAccessPolicy.Open).Id;
            var window = Guid.NewGuid();
            app.Send(new OpenWindow(window, workspace, Saved: false, null, spaceId, [], RestoresTabs: true));
            foreach (var address in new[] { "https://video.example/watch", "https://news.example/today" })
                app.Send(new OpenAddress(workspace, window, spaceId, Guid.NewGuid(), address));
            var space = app.Workspace(workspace).Current.Spaces.Single(space => space.Id == spaceId);
            var tabs = new[] { "video.example", "news.example" }.Select(host => space.Tabs.Single(tab => Origin(tab)?.Host == host)).ToArray();
            (chosenTab, otherTab, site) = (tabs[0].Id, tabs[1].Id, Origin(tabs[0])!);

            // Before any choice, the page opens on the default engine and keeps its state when it closes.
            var before = Guid.NewGuid();
            app.Send(new OpenPage(before, workspace, spaceId, chosenTab, window));
            Assert.Equal(EngineKind.Chromium, CreatedOn(before, chromium, webKit));
            app.Report(chromiumEngine, new PageCreated(before));
            app.Send(new ReleasePage(before, KeepsState: true));
            app.Report(chromiumEngine, new PageClosed(before, new PageRestoreState(tabs[0].Url!, [1, 2, 3])));

            // The site's next page opens on the chosen engine, which never takes what another engine kept.
            app.Send(new ChooseSiteEngine(spaceId, site, EngineKind.WebKit));
            var chosen = Guid.NewGuid();
            app.Send(new OpenPage(chosen, workspace, spaceId, chosenTab, window));
            Assert.Equal(new CreatePage(chosen, space.ProfileId, IsPrivate: false, window, RestoreState: null),
                webKit.Commands.OfType<CreatePage>().Single());
            var other = Guid.NewGuid();
            app.Send(new OpenPage(other, workspace, spaceId, otherTab, window));
            Assert.Equal(EngineKind.Chromium, CreatedOn(other, chromium, webKit));

            // A private Space's choice holds there alone and stays in memory.
            var privateWorkspace = TestWorkspaces.Opened(app.Send(new OpenWorkspace(WorkspaceKind.Private, Seed: null)));
            var privateSpace = app.Workspace(privateWorkspace).Current.Spaces.Single().Id;
            var otherSite = Origin(tabs[1])!;
            app.Send(new ChooseSiteEngine(privateSpace, otherSite, EngineKind.WebKit));
            app.Send(new ReleasePage(other, KeepsState: false));
            var stillDefault = Guid.NewGuid();
            app.Send(new OpenPage(stillDefault, workspace, spaceId, otherTab, window));
            Assert.Equal(EngineKind.Chromium, CreatedOn(stillDefault, chromium, webKit));

            // An engine this device did not register, an origin that is not one and a locked Space are refused.
            using (var webKitOnly = new OdeApp()) {
                webKitOnly.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: true), _ => { });
                Assert.Equal(new UnregisteredEngine(EngineKind.Chromium), Assert.Throws<Rejected>(() =>
                    webKitOnly.Send(new ChooseSiteEngine(Guid.NewGuid(), site, EngineKind.Chromium))).Rejection);
            }
            var blank = new SiteOrigin("https", "", 443);
            Assert.Equal(new InvalidSiteOrigin(blank), Assert.Throws<Rejected>(() =>
                app.Send(new ChooseSiteEngine(spaceId, blank, EngineKind.WebKit))).Rejection);
            var guarded = app.Workspace(workspace).Current.Spaces.First(space => space.Settings.AccessPolicy != SpaceAccessPolicy.Open).Id;
            app.Send(new LockSpace(guarded));
            Assert.Equal(new SpaceLocked(guarded), Assert.Throws<Rejected>(() =>
                app.Send(new ChooseSiteEngine(guarded, site, EngineKind.WebKit))).Rejection);
        }

        // The persistent session's choice is kept, and the private Space's is not.
        var (relaunched, persistent, _) = DeviceApp(directory);
        using var relaunchedDisposal = relaunched;
        var (chromiumAgain, webKitAgain) = (new RecordingEngine(), new RecordingEngine());
        relaunched.RegisterEngine(new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: true),
            chromiumAgain.Run);
        relaunched.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: false), webKitAgain.Run);
        var relaunchedWindow = Guid.NewGuid();
        relaunched.Send(new OpenWindow(relaunchedWindow, persistent, Saved: false, null, null, [], RestoresTabs: true));
        var (kept, unkept) = (Guid.NewGuid(), Guid.NewGuid());
        relaunched.Send(new OpenPage(kept, persistent, spaceId, chosenTab, relaunchedWindow));
        relaunched.Send(new OpenPage(unkept, persistent, spaceId, otherTab, relaunchedWindow));
        Assert.Equal(EngineKind.WebKit, CreatedOn(kept, chromiumAgain, webKitAgain));
        Assert.Equal(EngineKind.Chromium, CreatedOn(unkept, chromiumAgain, webKitAgain));
    }

    [Fact]
    public void SpaceEnginePersistsClearsCleansUpOnDeletionAndRespectsPrecedence() {
        using var directory = new StorageDirectory();
        Guid webKitSpace, defaultSpace;
        {
            var (app, workspace, spaces) = DeviceApp(directory);
            using var disposal = app;
            var (chromium, webKit) = (new RecordingEngine(), new RecordingEngine());
            var chromiumEngine = app.RegisterEngine(
                new EngineRegistration(EngineKind.Chromium, [.. EngineCapability.Required, EngineCapability.InternalPages], IsDefault: true),
                chromium.Run);
            var webKitEngine = app.RegisterEngine(
                new EngineRegistration(EngineKind.WebKit, [.. EngineCapability.Required, EngineCapability.ProtectedMedia], IsDefault: false),
                webKit.Run);
            webKitSpace = SpaceId(spaces[0]!);
            defaultSpace = SpaceId(spaces[1]!);
            var window = Guid.NewGuid();
            app.Send(new OpenWindow(window, workspace, Saved: false, null, webKitSpace, [], RestoresTabs: true));

            // Assigning WebKit to a Space updates EnginePreferences without starting Chromium or moving open pages.
            var changed = app.Send(new SelectSpaceEngine(webKitSpace, EngineKind.WebKit));
            Assert.Equal([new SpaceEngineRule(webKitSpace, EngineKind.WebKit)],
                Assert.Single(changed.OfType<EnginePreferencesChanged>()).Preferences.SpaceRules);
            Assert.Empty(chromium.Commands);
            Assert.Empty(webKit.Commands);

            // Space engine > Device default > Product default.
            var (_, webKitTabPage) = LiveTab(app, webKitEngine, workspace, window, webKitSpace, "https://example.com/start");
            Assert.Equal(EngineKind.WebKit, CreatedOn(webKitTabPage, chromium, webKit));
            Assert.Empty(chromium.Commands);

            var (_, defaultTabPage) = LiveTab(app, chromiumEngine, workspace, window, defaultSpace, "https://example.com/other");
            Assert.Equal(EngineKind.Chromium, CreatedOn(defaultTabPage, chromium, webKit));

            // Site rule > Space engine; leaving a site-ruled origin returns to the Space's engine.
            var siteRuleUrl = "https://site-ruled.example/app";
            app.Send(new ChooseSiteEngine(webKitSpace, new WebAddress(siteRuleUrl).Origin!, EngineKind.Chromium));
            app.Report(webKitEngine, new NavigationStarted(webKitTabPage, siteRuleUrl, SameDocument: false));
            app.Drain();
            Assert.Equal(webKitTabPage, Assert.IsType<CreatePage>(chromium.Commands[^1]).PageId);
            app.Report(chromiumEngine, new PageCreated(webKitTabPage));
            app.Drain();

            // Internal URLs skip rehosting when the Space engine lacks InternalPages.
            app.Report(chromiumEngine, new NavigationStarted(webKitTabPage, "chrome://settings", SameDocument: false));
            Assert.Empty(app.Drain().OfType<PageRehosted>());

            // Navigating to a non-ruled site returns to the Space's WebKit engine.
            app.Report(chromiumEngine, new NavigationStarted(webKitTabPage, "https://example.com/back", SameDocument: false));
            app.Drain();
            Assert.Equal(webKitTabPage, Assert.IsType<CreatePage>(webKit.Commands[^1]).PageId);
            app.Report(webKitEngine, new PageCreated(webKitTabPage));
            app.Drain();

            // Per-page override > Site rule > Space engine (same origin does not bounce back to WebKit).
            app.Send(new RehostPage(webKitTabPage, EngineKind.Chromium));
            app.Report(webKitEngine, new BeforeUnloadAnswered(webKitTabPage, Proceeds: true));
            app.Drain();
            app.Report(chromiumEngine, new PageCreated(webKitTabPage));
            app.Drain();
            app.Report(chromiumEngine, new NavigationStarted(webKitTabPage, "https://example.com/subpage", SameDocument: false));
            app.Report(chromiumEngine, new NavigationCommitted(webKitTabPage, "https://example.com/subpage", SameDocument: false));
            Assert.Empty(app.Drain().OfType<PageRehosted>());

            // Protected media auto-move > Per-page override (unless an explicit site rule exists).
            app.Report(chromiumEngine, new ProtectedMediaUnavailable(webKitTabPage, KeySystem.Widevine));
            app.Report(chromiumEngine, new BeforeUnloadAnswered(webKitTabPage, Proceeds: true));
            var mediaMove = app.Drain();
            Assert.Equal(RehostReason.ProtectedMedia, Assert.Single(mediaMove.OfType<PageRehosted>()).Reason);
            app.Report(webKitEngine, new PageCreated(webKitTabPage));
            app.Drain();

            // Known protected-media service > Space engine when the Space engine is Chromium.
            app.Send(new SelectSpaceEngine(defaultSpace, EngineKind.Chromium));
            var (_, netflixPage) = LiveTab(app, webKitEngine, workspace, window, defaultSpace, "https://www.netflix.com/browse");
            Assert.Equal(EngineKind.WebKit, CreatedOn(netflixPage, chromium, webKit));

            // Locked Space and unregistered engine are refused.
            app.Send(new LockSpace(defaultSpace));
            Assert.Equal(new SpaceLocked(defaultSpace), Assert.Throws<Rejected>(() =>
                app.Send(new SelectSpaceEngine(defaultSpace, EngineKind.WebKit))).Rejection);
            TestGrants.Unlock(app.Send, workspace, defaultSpace);
            app.Send(new SelectSpaceEngine(defaultSpace, null));
            Assert.Equal([new SpaceEngineRule(webKitSpace, EngineKind.WebKit)],
                app.Query(new GetEnginePreferences()).SpaceRules);
        }

        // Persists across relaunch in device_space_engine, clears back to null, and cleans up on Space deletion.
        {
            var (relaunched, workspace, spaces) = DeviceApp(directory);
            using var disposal = relaunched;
            var (chromium, webKit) = (new RecordingEngine(), new RecordingEngine());
            var chromiumEngine = relaunched.RegisterEngine(
                new EngineRegistration(EngineKind.Chromium, EngineCapability.Required, IsDefault: true), chromium.Run);
            var webKitEngine = relaunched.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: false),
                webKit.Run);
            Assert.Equal([new SpaceEngineRule(webKitSpace, EngineKind.WebKit)],
                relaunched.Query(new GetEnginePreferences()).SpaceRules);

            var window = Guid.NewGuid();
            relaunched.Send(new OpenWindow(window, workspace, Saved: false, null, webKitSpace, [], RestoresTabs: true));
            var page = Guid.NewGuid();
            var tab = relaunched.Workspace(workspace).Current.Spaces.Single(space => space.Id == webKitSpace).Tabs.First();
            relaunched.Send(new OpenPage(page, workspace, webKitSpace, tab.Id, window));
            Assert.Equal(EngineKind.WebKit, CreatedOn(page, chromium, webKit));
            Assert.Empty(chromium.Commands);

            // Clearing back to Default (null) removes the Space rule.
            relaunched.Send(new SelectSpaceEngine(webKitSpace, null));
            Assert.Empty(relaunched.Query(new GetEnginePreferences()).SpaceRules);

            // Deleting a Space cleans up its device_space_engine entry.
            relaunched.Send(new SelectSpaceEngine(defaultSpace, EngineKind.WebKit));
            Assert.Equal([new SpaceEngineRule(defaultSpace, EngineKind.WebKit)],
                relaunched.Query(new GetEnginePreferences()).SpaceRules);
            var operation = Guid.NewGuid();
            relaunched.Send(new BeginDeletingSpace(workspace, window, defaultSpace, operation));
            var profileId = ProfileId(spaces[1]!);
            relaunched.Send(new DeleteProfileData(Guid.NewGuid(), profileId, Ephemeral: false));
            relaunched.Report(chromiumEngine, new DataErased(
                Assert.IsType<EraseProfileData>(chromium.Commands.Last(c => c is EraseProfileData)).ErasureId, Erased: true));
            relaunched.Report(webKitEngine, new DataErased(
                Assert.IsType<EraseProfileData>(webKit.Commands.Last(c => c is EraseProfileData)).ErasureId, Erased: true));
            relaunched.Send(new FinishDeletingSpace(workspace, window, defaultSpace, operation));
            Assert.Empty(relaunched.Query(new GetEnginePreferences()).SpaceRules);
        }
    }
}
