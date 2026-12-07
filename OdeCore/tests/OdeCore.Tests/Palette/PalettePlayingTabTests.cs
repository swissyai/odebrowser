using System.Text.Json.Nodes;

using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// Live audible / playing tab retrieval in the Command Bar: phrases that ask
/// which tab is playing audio surface and lead with live playing open, pinned,
/// and saved tabs, while leaving ordinary searches, addresses, MediaFinder
/// requests, the shown tab, and locked Spaces untouched.
public sealed partial class BrowserContractsTests {
    #region Actions - Request matching

    [Theory]
    [InlineData("playing")]
    [InlineData("playing now")]
    [InlineData("now playing")]
    [InlineData("whats playing")]
    [InlineData("what's playing")]
    [InlineData("what’s playing")]
    [InlineData("What's Playing?")]
    [InlineData("what is playing")]
    [InlineData("playing tab")]
    [InlineData("playing tabs")]
    [InlineData("tab playing")]
    [InlineData("tabs playing")]
    [InlineData("audible")]
    [InlineData("audible tab")]
    [InlineData("audible tabs")]
    [InlineData("noisy tab")]
    [InlineData("noisy tabs")]
    [InlineData("sound tab")]
    [InlineData("sound tabs")]
    [InlineData("audio tab")]
    [InlineData("audio tabs")]
    [InlineData("tab playing audio")]
    [InlineData("tabs playing audio")]
    [InlineData("tab playing sound")]
    [InlineData("tabs playing sound")]
    [InlineData("which tab is playing")]
    [InlineData("which tab is playing audio")]
    [InlineData("which tab is playing sound")]
    [InlineData("what tab is playing")]
    [InlineData("what tab is playing audio")]
    [InlineData("what tab is playing sound")]
    [InlineData("which tab is making noise")]
    [InlineData("what tab is making noise")]
    [InlineData("where is sound coming from")]
    [InlineData("where is the sound coming from")]
    [InlineData("wheres sound coming from")]
    [InlineData("where's sound coming from")]
    [InlineData("where’s the sound coming from?")]
    [InlineData("where is audio coming from")]
    [InlineData("where is the audio coming from")]
    [InlineData("where's audio coming from")]
    [InlineData("where’s the audio coming from?")]
    public void PlayingTabRequestMatchesPlainPhrases(string text) =>
        Assert.True(PlayingTabRequest.Matches(text));

    [Theory]
    [InlineData("")]
    [InlineData("   ")]
    [InlineData("audible.com")]
    [InlineData("playing.fm")]
    [InlineData("https://playing.example")]
    [InlineData("continue playing")]
    [InlineData("what was i playing")]
    [InlineData("resume playing")]
    [InlineData("playing guitar")]
    [InlineData("audible books")]
    [InlineData("sound design")]
    public void PlayingTabRequestRejectsAddressesMediaRequestsAndOrdinarySearches(string text) =>
        Assert.False(PlayingTabRequest.Matches(text));

    [Fact]
    public void PlayingTabDetailFormatsWithAndWithoutSubtitle() {
        Assert.Equal("Playing audio", PlayingTabRequest.Detail(""));
        Assert.Equal("Playing audio · music.example", PlayingTabRequest.Detail("music.example"));
    }

    #endregion

    #region Actions - Surfacing and leading

    [Theory]
    [InlineData("what's playing")]
    [InlineData("audible tab")]
    [InlineData("playing")]
    [InlineData("noisy tab")]
    [InlineData("where's the sound coming from")]
    public void LivePlayingOpenTabSurfacesAndLeadsWithPlayingAudioDetail(string query) {
        var (playing, quiet, shown) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        var (session, space) = PaletteSession([
            OpenTab(playing, "Lo-Fi Radio", "https://radio.example/stream"),
            OpenTab(quiet, "Inbox", "https://mail.example/"),
            OpenTab(shown, "Notes", "https://notes.example/"),
        ]);
        using var device = new TestDevice(session);
        var window = device.Open(space, (space, shown));
        device.ShowPage(window, space, playing, Showing("https://radio.example/stream") with { Media = PageMediaActivity.Playing });

        var answer = device.Query(Asking(window, query));

        Assert.Equal(PaletteSection.TopHit, answer.Groups[0].Section);
        var lead = Assert.Single(answer.Groups[0].Rows);
        Assert.Equal((PaletteRowKind.Tab, playing, "Lo-Fi Radio", "Playing audio · radio.example"),
            (lead.Kind, lead.TabId, lead.Title, lead.Subtitle));
        var allRows = AllRows(answer);
        Assert.Single(allRows, row => row.TabId == playing);
        Assert.DoesNotContain(allRows, row => row.TabId == quiet || row.TabId == shown);
    }

    [Fact]
    public void ShownPlayingTabIsExcludedFromPlayingTabResults() {
        var (shownPlaying, otherQuiet) = (Guid.NewGuid(), Guid.NewGuid());
        var (session, space) = PaletteSession([
            OpenTab(shownPlaying, "Current Stream", "https://stream.example/live"),
            OpenTab(otherQuiet, "Reading List", "https://docs.example/"),
        ]);
        using var device = new TestDevice(session);
        var window = device.Open(space, (space, shownPlaying));
        device.ShowPage(window, space, shownPlaying, Showing("https://stream.example/live") with { Media = PageMediaActivity.Playing });

        var answer = device.Query(Asking(window, "audible tab"));

        Assert.DoesNotContain(AllRows(answer), row => row.TabId == shownPlaying || row.TabId == otherQuiet);
    }

    [Fact]
    public void LivePlayingPinnedTabSurfacesThroughSavedTabFinderWithoutDuplicates() {
        var (pinned, shown) = (Guid.NewGuid(), Guid.NewGuid());
        var (session, space) = PaletteSession([
            PinnedTab(pinned, "Jazz FM", "https://jazz.example/live", "https://jazz.example/"),
            OpenTab(shown, "Work", "https://work.example/"),
        ]);
        using var device = new TestDevice(session);
        var window = device.Open(space, (space, shown));
        device.ShowPage(window, space, pinned, Showing("https://jazz.example/live") with { Media = PageMediaActivity.Playing });

        var answer = device.Query(Asking(window, "audible tab"));

        Assert.Equal(PaletteSection.TopHit, answer.Groups[0].Section);
        var lead = Assert.Single(answer.Groups[0].Rows);
        Assert.Equal((PaletteRowKind.PinnedTab, pinned, "Jazz FM", "Playing audio · jazz.example"),
            (lead.Kind, lead.TabId, lead.Title, lead.Subtitle));
        Assert.Single(AllRows(answer), row => row.TabId == pinned);
    }

    [Fact]
    public void MultiplePlayingTabsAllSurfaceWithoutDuplicateTabIds() {
        var (openPlaying, pinnedPlaying, shown) = (Guid.NewGuid(), Guid.NewGuid(), Guid.NewGuid());
        var (session, space) = PaletteSession([
            OpenTab(openPlaying, "Podcast Episode", "https://pods.example/ep1"),
            PinnedTab(pinnedPlaying, "Ambient Radio", "https://ambient.example/stream", "https://ambient.example/"),
            OpenTab(shown, "Editor", "https://editor.example/"),
        ]);
        using var device = new TestDevice(session);
        var window = device.Open(space, (space, shown));
        device.ShowPage(window, space, openPlaying, Showing("https://pods.example/ep1") with { Media = PageMediaActivity.Playing });
        device.ShowPage(window, space, pinnedPlaying, Showing("https://ambient.example/stream") with { Media = PageMediaActivity.Playing });

        var rows = AllRows(device.Query(Asking(window, "which tab is playing audio")));
        var tabRows = rows.Where(row => row.TabId is not null).ToList();

        Assert.Equal(2, tabRows.Count);
        Assert.Equal(2, tabRows.Select(row => row.TabId!.Value).Distinct().Count());
        Assert.Contains(tabRows, row => row.TabId == openPlaying && row.Kind == PaletteRowKind.Tab
            && row.Subtitle == "Playing audio · pods.example");
        Assert.Contains(tabRows, row => row.TabId == pinnedPlaying && row.Kind == PaletteRowKind.PinnedTab
            && row.Subtitle == "Playing audio · ambient.example");
    }

    private static readonly DateTimeOffset FixedNow = new(2026, 11, 18, 9, 0, 0, TimeSpan.Zero);

    [Fact]
    public void EndToEndOdeAppReflectsLivePlayingStateChangesAndClearsWhenStopped() {
        using var directory = new StorageDirectory();
        var now = FixedNow;
        var (app, engine, workspace, space, _, window) = StoredBrowsing(directory, new TestClock(now));
        using var disposal = app;
        const string PlayingUrl = "https://video.example/watch/live";
        var (playingTab, playingPage) = (Guid.NewGuid(), Guid.NewGuid());
        app.Send(new OpenTab(workspace, window, space, playingTab, new TabContent(PlayingUrl, null, "Live Concert"), TabPlacement.Current,
            null, Shows: false));
        app.Send(new OpenPage(playingPage, workspace, space, playingTab, window));
        app.Report(engine, new PageCreated(playingPage));
        app.Send(new ShowTab(window, space, TabOf(app, workspace, space)));
        app.Drain();

        Assert.DoesNotContain(AllRows(app.Query(Asking(window, "audible tab"))), row => row.TabId == playingTab);

        app.Report(engine, new PageStateChanged(playingPage, Showing(PlayingUrl, "Live Concert") with { Media = PageMediaActivity.Playing }));
        app.Drain();

        var answer = app.Query(Asking(window, "where is the sound coming from?"));
        var lead = Assert.Single(answer.Groups[0].Rows);
        Assert.Equal(PaletteSection.TopHit, answer.Groups[0].Section);
        Assert.Equal((PaletteRowKind.Tab, playingTab, "Live Concert", "Playing audio · video.example"),
            (lead.Kind, lead.TabId, lead.Title, lead.Subtitle));

        app.Report(engine, new PageStateChanged(playingPage, Showing(PlayingUrl, "Live Concert") with { Media = PageMediaActivity.None }));
        app.Drain();

        Assert.DoesNotContain(AllRows(app.Query(Asking(window, "where is the sound coming from?"))), row => row.TabId == playingTab);
    }

    [Theory]
    [InlineData("playing")]
    [InlineData("audible tab")]
    public void EmptyPlayingTabsBehavesIdenticallyToBefore(string query) {
        var (tab, shown) = (Guid.NewGuid(), Guid.NewGuid());
        var (session, space) = PaletteSession([
            OpenTab(tab, "Music Stream", "https://music.example/"),
            OpenTab(shown, "Notes", "https://notes.example/"),
        ]);
        using var device = new TestDevice(session);
        var window = device.Open(space, (space, shown));
        var spaceState = device.Authority.Current.Space(space)!;
        var now = FixedNow;

        var withoutPlaying = new Palette(spaceState, shown, isPrivate: false, allowsInternalPages: true, AppPreferences.Default,
            SearchCatalog.Starting("en", "US"), PaletteMemory.Starting(now), [], now, zone: null, measurement: null, playedMedia: null,
            playing: new HashSet<Guid>());
        var defaultPalette = new Palette(spaceState, shown, isPrivate: false, allowsInternalPages: true, AppPreferences.Default,
            SearchCatalog.Starting("en", "US"), PaletteMemory.Starting(now), [], now);

        var rows = AllRows(device.Query(Asking(window, query)));
        Assert.DoesNotContain(rows, row => row.TabId == tab);
        Assert.Equal(AllRows(defaultPalette.Answer(Asking(window, query))).Select(row => (row.Kind, row.Title, row.Subtitle, row.TabId)),
            AllRows(withoutPlaying.Answer(Asking(window, query))).Select(row => (row.Kind, row.Title, row.Subtitle, row.TabId)));
    }

    [Theory]
    [InlineData("continue playing")]
    [InlineData("what was i playing")]
    public void MediaContinuationRequestsStillReturnMediaFinderRowsWhileATabPlays(string query) {
        using var directory = new StorageDirectory();
        var now = FixedNow;
        var (app, engine, workspace, space, page, window) = StoredBrowsing(directory, new TestClock(now));
        using var disposal = app;
        const string PlayingUrl = "https://video.example/watch/night-train";
        var (playingTab, playingPage) = (Guid.NewGuid(), Guid.NewGuid());
        app.Send(new OpenTab(workspace, window, space, playingTab, new TabContent(PlayingUrl, null, "Night Train"), TabPlacement.Current,
            null, Shows: false));
        app.Send(new OpenPage(playingPage, workspace, space, playingTab, window));
        app.Report(engine, new PageCreated(playingPage));
        Browse(app, engine, page, PlayingUrl, "Night Train");
        app.Send(new RememberMediaPlayback(workspace, space, playingTab, PlayingUrl, "Night Train", null, null, true, 1800, 600, now));
        app.Send(new ShowTab(window, space, TabOf(app, workspace, space)));
        app.History!.Flush();
        app.Report(engine, new PageStateChanged(playingPage, Showing(PlayingUrl) with { Media = PageMediaActivity.Playing }));
        app.Drain();

        var lead = AllRows(app.Query(Asking(window, query))).First();
        Assert.True(lead.ContinuesMedia);
        Assert.Equal((PaletteRowKind.Tab, playingTab, "Continue Night Train"), (lead.Kind, lead.TabId, lead.Title));
    }

    [Fact]
    public void LockedSpaceOffersNoPlayingTabs() {
        var session = GuardedSession();
        var identity = Identity(session);
        using var device = new TestDevice(session);
        var window = device.Open(identity.Space);
        var savedPlayingTab = Guid.Parse(session["spaces"]![0]!["tabs"]![0]!["id"]!["rawValue"]!.GetValue<string>());

        Unlock(device.Send, device.Workspace, identity.Space);
        device.Send(new OpenTab(device.Workspace, window, identity.Space, Guid.NewGuid(),
            new TabContent("https://foreground.example/", null, "Foreground"), TabPlacement.Current, null, Shows: true));
        device.ShowPage(window, identity.Space, savedPlayingTab, Showing("https://example.com/") with { Media = PageMediaActivity.Playing });
        var unlockedLead = Assert.Single(device.Query(Asking(window, "audible tab")).Groups[0].Rows);
        Assert.Equal((savedPlayingTab, "Playing audio · Articles · example.com"), (unlockedLead.TabId, unlockedLead.Subtitle));

        device.Send(new LockSpace(identity.Space));
        foreach (string query in new[] { "audible tab", "playing", "what's playing" }) {
            var locked = device.Query(Asking(window, query));
            Assert.All(locked.Groups, group => Assert.Contains(group.Section, new[] { PaletteSection.Intent, PaletteSection.Actions }));
            Assert.DoesNotContain(AllRows(locked), row => row.TabId is not null);
        }
    }

    #endregion

    #region Actions - Helpers

    private static JsonObject PinnedTab(Guid id, string title, string url, string savedUrl) => new() {
        ["id"] = SwiftId(id),
        ["title"] = title,
        ["url"] = url,
        ["placement"] = "pinned",
        ["savedURL"] = savedUrl,
        ["symbol"] = "globe",
        ["lastActivatedAt"] = (FixedNow.AddDays(-7) - new DateTimeOffset(2001, 1, 1, 0, 0, 0, TimeSpan.Zero)).TotalSeconds,
    };

    private static List<PaletteRow> AllRows(PaletteAnswer answer) =>
        [.. answer.Groups.SelectMany(group => group.Rows)];

    #endregion
}
