using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// What pages played, which history remembers with their places on this
/// device while remembering what played is on, and the Command Bar's rows
/// that go back to it: only for text that plainly asks, never for an
/// ordinary search.
public sealed partial class BrowserContractsTests {
    #region Actions - Remembering what played

    [Fact]
    public void HistoryKeepsWhatAPagePlayedWithItsPlaceAndALaterReportReplacesIt() {
        using var directory = new StorageDirectory();
        var space = Guid.NewGuid();
        using var store = OpenHistory(directory);
        store.RememberMedia(space, "https://video.example/watch/1", "Unvisited", null, null, isVideo: true, 600, 30, Morning);
        store.Visit(space, Entry("https://video.example/watch/1", "Video Site", Morning), Morning);
        store.RememberMedia(space, "https://video.example/watch/1", "Lupin", "Part 3", null, isVideo: true, 2880, 600, Morning.AddMinutes(10));
        store.RememberMedia(space, "https://video.example/watch/1", "Older", null, null, isVideo: true, 2880, 60, Morning.AddMinutes(5));
        store.RememberMedia(space, "https://video.example/watch/1", "Lupin", "Part 3", null, isVideo: true, 2880, 1380,
            Morning.AddMinutes(30));
        store.Flush();

        var played = Assert.Single(store.PlayedMedia(space, 10));
        Assert.Equal(("Lupin", "Part 3", "Video Site", true, 1380.0, Morning.AddMinutes(30)),
            (played.Title, played.Artist, played.PageTitle, played.IsVideo, played.Position, played.PlayedAt));
        Assert.Empty(store.PlayedMedia(Guid.NewGuid(), 10));
    }

    [Fact]
    public void WhatAPagePlayedGoesWithItsPlaceSiteTimeRangeRetentionAndSpace() {
        using var directory = new StorageDirectory();
        var space = Guid.NewGuid();
        using var store = OpenHistory(directory);
        void Played(string url, DateTimeOffset at) {
            store.Visit(space, Entry(url, "Page", at), at);
            store.RememberMedia(space, url, "Show " + url, null, null, isVideo: null, 600, 60, at);
        }
        string[] Remembered() {
            store.Flush();
            return [.. store.PlayedMedia(space, 10).Select(media => media.Url)];
        }

        Played("https://a.example/1", Morning);
        Played("https://sub.b.example/2", Morning.AddHours(1));
        Played("https://c.example/3", Morning.AddHours(2));
        Played("https://d.example/4", Morning.AddDays(-30));
        Played("https://e.example/5", Morning.AddHours(3));
        Assert.Equal(5, Remembered().Length);

        store.Remove(space, "https://a.example/1");
        store.RemoveSite(space, "https://b.example/");
        store.RemoveVisits(space, Morning.AddHours(2), Morning.AddHours(2).AddMinutes(1));
        store.Expire(space, Morning.AddDays(-1));
        Assert.Equal(["https://e.example/5"], Remembered());

        store.Clear(space);
        Assert.Empty(Remembered());
    }

    [Fact]
    public void OnlyThePersistentSessionRemembersAndTurningItOffForgetsEverything() {
        using var directory = new StorageDirectory();
        var (app, engine, workspace, space, page, _) = StoredBrowsing(directory);
        using var disposal = app;
        Browse(app, engine, page, "https://video.example/watch/1", "Video Site");
        string url = app.Workspace(workspace).Current.Space(space)!.History[0].Url;
        var tab = TabOf(app, workspace, space);
        app.Send(new RememberMediaPlayback(workspace, space, tab, url, "Lupin", null, null, IsVideo: true, 2880, 600, Morning));
        app.Send(new RememberMediaPlayback(workspace, Guid.NewGuid(), tab, url, "Elsewhere", null, null, IsVideo: true, 2880, 600, Morning));
        app.History!.Flush();
        Assert.Equal("Lupin", Assert.Single(app.History.PlayedMedia(space, 10)).Title);

        // A private window's Spaces are not the persistent session's.
        var privateWorkspace = TestWorkspaces.Open(app, SavedSession().Document["session"]!.DeepClone(), WorkspaceKind.Private);
        var privateSpace = app.Workspace(privateWorkspace).Current.Spaces[0].Id;
        app.Send(new RememberMediaPlayback(privateWorkspace, privateSpace, TabOf(app, privateWorkspace, privateSpace), url, "Private", null,
            null, IsVideo: true, 2880, 600, Morning.AddHours(1)));
        app.History.Flush();
        Assert.Equal("Lupin", Assert.Single(app.History.PlayedMedia(space, 10)).Title);
        Assert.Empty(app.History.PlayedMedia(privateSpace, 10));

        var preferences = app.Workspace(workspace).Current.AppPreferences ?? AppPreferences.Default;
        Assert.True(preferences.RemembersMedia);
        app.Send(new SetAppPreferences(workspace, preferences with { RemembersMedia = false }));
        app.Send(new RememberMediaPlayback(workspace, space, tab, url, "After", null, null, IsVideo: true, 2880, 700, Morning.AddHours(2)));
        app.History.Flush();
        Assert.Empty(app.History.PlayedMedia(space, 10));

        app.Send(new SetAppPreferences(workspace, preferences with { RemembersMedia = true }));
        app.Send(new RememberMediaPlayback(workspace, space, tab, url, "Again", null, null, IsVideo: true, 2880, 700, Morning.AddHours(3)));
        app.History.Flush();
        Assert.Equal("Again", Assert.Single(app.History.PlayedMedia(space, 10)).Title);
    }

    [Fact]
    public void TheSwitchIsStoredOnlyWhenItDiffersFromItsOneDefault() {
        Assert.True(AppPreferences.Default.RemembersMedia);
        Assert.Equal(AppPreferences.RemembersMediaByDefault, AppPreferences.Default.RemembersMedia);
        var off = AppPreferences.Default with { RemembersMedia = false };
        Assert.False(StoredSessionCodec.Encode(AppPreferences.Default).ContainsKey("remembersMedia"));
        Assert.False(StoredSessionCodec.DecodeAppPreferences(StoredSessionCodec.Encode(off)).RemembersMedia);
        Assert.True(StoredSessionCodec.DecodeAppPreferences(StoredSessionCodec.Encode(AppPreferences.Default)).RemembersMedia);
    }

    #endregion

    #region Actions - Going back in the Command Bar

    [Theory]
    [InlineData("continue watching", true)]
    [InlineData("Keep watching", true)]
    [InlineData("resume watching", true)]
    [InlineData("What was I watching?", true)]
    [InlineData("play the show I've been watching", true)]
    [InlineData("play the show I’ve been watching", true)]
    [InlineData("play what I was watching", true)]
    [InlineData("continue listening", false)]
    [InlineData("resume my podcast", false)]
    [InlineData("continue playing", null)]
    [InlineData("continue the movie", true)]
    [InlineData("resume my series", true)]
    [InlineData("continue my album", false)]
    [InlineData("resume the music", false)]
    [InlineData("continue  watching", true)]
    public void APhraseThatAsksToGoBackNamesTheKindItAsksFor(string text, bool? kind) {
        var request = Assert.IsType<MediaRequest>(MediaRequest.Of(text));
        Assert.Equal((kind, 0), (request.Kind, request.Words.Count));
    }

    /// What the request names, without small words and the words that only
    /// name a kind, which set the kind instead, and whether it states the
    /// request by saying what was being done or naming a kind.
    [Theory]
    [InlineData("continue lupin", "lupin", null, "Bare")]
    [InlineData("resume netflix", "netflix", null, "Bare")]
    [InlineData("continue watching the office", "office", true, "Stated")]
    [InlineData("resume listening to hardcore history", "hardcore history", false, "Stated")]
    [InlineData("keep watching lupin", "lupin", true, "Stated")]
    [InlineData("continue playing tetris", "tetris", null, "Stated")]
    [InlineData("continue mr. robot", "mr robot", null, "Bare")]
    [InlineData("continue star trek: discovery", "star trek discovery", null, "Bare")]
    [InlineData("Resume: Night Train", "night train", null, "Bare")]
    [InlineData("continue the office episode", "office", true, "Stated")]
    [InlineData("resume my podcast hardcore", "hardcore", false, "Stated")]
    [InlineData("continue the show severance", "severance", true, "Stated")]
    [InlineData("continue the office!", "office", null, "Bare")]
    public void ContinueOrResumeAndWordsNameWhatToGoBackTo(string text, string words, bool? kind, string asking) {
        var request = Assert.IsType<MediaRequest>(MediaRequest.Of(text));
        Assert.Equal((words, kind, asking), (string.Join(' ', request.Words), request.Kind, request.Asking.ToString()));
    }

    /// Address-shaped text, a single word, small words alone, a kind alone,
    /// "keep" without what was being done, and kinds that disagree ask
    /// nothing.
    [Theory]
    [InlineData("resume.com")]
    [InlineData("resume.io builder")]
    [InlineData("continue.dev")]
    [InlineData("continue lupin.example")]
    [InlineData("continue netflix.com/browse")]
    [InlineData("resume https://video.example/watch/lupin")]
    [InlineData("continue from 10:30")]
    [InlineData("continue a/b testing")]
    [InlineData("continue")]
    [InlineData("lupin")]
    [InlineData("continue the")]
    [InlineData("continue to my")]
    [InlineData("continue watching the")]
    [InlineData("continue movie")]
    [InlineData("keep lupin")]
    [InlineData("continue watching the lupin podcast")]
    public void TextThatIsNoRequestAsksNothing(string text) => Assert.Null(MediaRequest.Of(text));

    [Fact]
    public void TheLastRememberedMediaThatTheTextNamesLeads() {
        var rows = MediaRows("continue watching");
        Assert.Equal(("Continue Lupin", PaletteRowKind.History, true), (rows[0].Title, rows[0].Kind, rows[0].ContinuesMedia));
        Assert.Equal("https://video.example/watch/lupin", rows[0].Address);
        Assert.Equal("Continue Lupin", MediaRows("continue lupin")[0].Title);
        Assert.Equal("Continue Lupin", MediaRows("resume part 3")[0].Title);
        Assert.Equal("Continue listening", MediaRows("continue listening")[0].Title);
        Assert.Equal("Continue Hardcore History", MediaRows("resume my podcast hardcore")[0].Title);
        Assert.Equal(["Continue listening", "Continue Hardcore History"],
            MediaRows("resume my podcast").Where(row => row.ContinuesMedia).Select(row => row.Title));
    }

    [Fact]
    public void RowsGoNewestFirstLeaveOutFinishedMediaAndNameWhereItStands() {
        var rows = MediaRows("continue playing").Where(row => row.ContinuesMedia).ToList();
        Assert.Equal(["Continue Lupin", "Continue listening", "Continue Hardcore History"], rows.Select(row => row.Title));
        Assert.Equal("video.example · 23 of 48 min", rows[0].Subtitle);
        Assert.StartsWith("audio.example · ", rows[1].Subtitle, StringComparison.Ordinal);
        Assert.Equal("play.rectangle", rows[0].Symbol);
        Assert.Equal("headphones", rows[1].Symbol);
    }

    [Fact]
    public void NothingRememberedOffersNothingAndTheSearchLeads() {
        var rows = MediaRows("continue watching", remembered: false);
        Assert.Equal(PaletteRowKind.Search, rows[0].Kind);
        Assert.DoesNotContain(rows, row => row.ContinuesMedia);
    }

    /// Ordinary searches that share a word with the phrases behave as they
    /// always did, however much history remembers playing.
    [Theory]
    [InlineData("resume")]
    [InlineData("continue")]
    [InlineData("play")]
    [InlineData("watching")]
    [InlineData("listening")]
    [InlineData("resume template")]
    [InlineData("resume builder")]
    [InlineData("resume examples")]
    [InlineData("resume format")]
    [InlineData("resume writing tips")]
    [InlineData("resume pdf")]
    [InlineData("play store")]
    [InlineData("play games")]
    [InlineData("play chess online")]
    [InlineData("netflix login")]
    [InlineData("netflix")]
    [InlineData("lupin cast")]
    [InlineData("lupin")]
    [InlineData("lupin season 4")]
    [InlineData("continue synonym")]
    [InlineData("continue in spanish")]
    [InlineData("continue education")]
    [InlineData("continuing education credits")]
    [InlineData("what to watch on netflix")]
    [InlineData("what to watch tonight")]
    [InlineData("watching movies online free")]
    [InlineData("listening skills")]
    [InlineData("podcast")]
    [InlineData("best podcasts 2026")]
    [InlineData("show me the money")]
    [InlineData("the show must go on")]
    [InlineData("keep calm and carry on")]
    [InlineData("keep")]
    [InlineData("resume meaning")]
    [InlineData("resume vs cv")]
    [InlineData("continue to checkout")]
    [InlineData("resume download")]
    [InlineData("continue the conversation")]
    [InlineData("watch history")]
    [InlineData("youtube history")]
    [InlineData("hardcore")]
    [InlineData("history channel")]
    [InlineData("resume video")]
    [InlineData("resume.com")]
    [InlineData("resume.io")]
    [InlineData("continue.dev")]
    [InlineData("continue lupin.example")]
    [InlineData("resume https://video.example/watch/lupin")]
    public void AnOrdinarySearchIsNeverTakenOverByWhatPlayed(string text) {
        var rows = MediaRows(text);
        Assert.DoesNotContain(rows, row => row.ContinuesMedia || row.Answer?.Id == "continue-watching");
        Assert.Equal(MediaRows(text, remembered: false).Select(row => (row.Kind, row.Title)), rows.Select(row => (row.Kind, row.Title)));
    }

    [Fact]
    public void WhereAndWhenReadAsPeopleSayThem() {
        var now = new DateTimeOffset(2026, 11, 18, 12, 0, 0, TimeSpan.Zero);
        Assert.Equal(["today", "yesterday", "3 days ago", "Nov 1"],
            new[] { now.AddHours(-1), now.AddDays(-1), now.AddDays(-3), now.AddDays(-17) }
                .Select(at => MediaFinder.When(at, now, TimeZoneInfo.Utc)));
        var netflix = new PlayedMedia("https://www.netflix.com/watch/81", "Netflix", null, null, null, true, 2880, 60, now);
        Assert.Equal("netflix.com · today", MediaFinder.Subtitle(netflix, now, TimeZoneInfo.Utc));
        Assert.Equal("Continue watching", MediaFinder.Title(netflix));
        Assert.Equal("Continue listening", MediaFinder.Title(netflix with { IsVideo = false }));
        Assert.Equal("netflix.com · 1 of 48 min", MediaFinder.Subtitle(netflix with { PageTitle = "Lupin | Netflix", Title = "Lupin" }, now,
            TimeZoneInfo.Utc));
        Assert.Equal("127.0.0.1 · today", MediaFinder.Subtitle(netflix with { Url = "http://127.0.0.1:8080/a", PageTitle = "" }, now,
            TimeZoneInfo.Utc));
        // The page's own title is never where the site shows.
        Assert.Equal("streamz.example · 1 of 48 min",
            MediaFinder.Subtitle(netflix with { Url = "https://streamz.example/w/1", Title = "Wednesday" }, now, TimeZoneInfo.Utc));
        Assert.Equal(["Continue Lupin", "Continue Your Spanish", "Resume Writing Tips", "Continue Resumes for Teens"],
            new[] { "Lupin", "Continue Your Spanish", "Resume Writing Tips", "Resumes for Teens" }
                .Select(title => MediaFinder.Title(netflix with { Title = title })));
    }

    /// A bare request leads only with media one of whose names, or whose
    /// site, its words name whole and cover more than half of; a weaker
    /// match shows directly under the search, and less shows nothing.
    [Theory]
    [InlineData("continue lupin", "Continue Lupin", true)]
    [InlineData("continue hardcore", "Continue Hardcore History", false)]
    [InlineData("resume dan", "Continue Hardcore History", false)]
    [InlineData("resume dan carlin", "Continue Hardcore History", true)]
    [InlineData("continue mr. robot", "Continue Mr. Robot", true)]
    [InlineData("continue star trek: discovery", "Continue Star Trek: Discovery", true)]
    [InlineData("continue the hardcore podcast", "Continue Hardcore History", true)]
    [InlineData("continue minutes", "Continue The History of Rome in 20 Minutes", false)]
    [InlineData("continue lup", "Continue Lupin", false)]
    [InlineData("continue lupin netflix", "Continue Lupin", true)]
    [InlineData("continue wednesday netflix", "Continue Wednesday", false)]
    [InlineData("continue lupin youtube", null, false)]
    [InlineData("continue spanish", "Continue Your Spanish", false)]
    [InlineData("resume write", "Continue How to Write a Resume", false)]
    [InlineData("resume builder", "Resume Builder", false)]
    [InlineData("continue lu", null, false)]
    [InlineData("continue the lupin podcast", null, false)]
    [InlineData("continue checkout", null, false)]
    public void ABareRequestLeadsOnlyWhenItPlainlyNamesOneName(string text, string? title, bool leads) {
        var rows = LibraryRows(text);
        var media = rows.Where(row => row.ContinuesMedia).Select(row => row.Title).FirstOrDefault();
        Assert.Equal(title, media);
        if (title is null) return;
        if (leads) Assert.Equal(title, rows[0].Title);
        else Assert.Equal((PaletteRowKind.Search, title), (rows[0].Kind, rows[1].Title));
    }

    /// Saying what was being done, or naming a kind of media, leads with
    /// media named by every word whole, the last perhaps by its first two
    /// letters, and nothing else.
    [Theory]
    [InlineData("continue watching lupin", "Continue Lupin")]
    [InlineData("continue watching lu", "Continue Lupin")]
    [InlineData("continue watching spanish", "Continue Your Spanish")]
    [InlineData("keep listening to dan", "Continue Hardcore History")]
    [InlineData("continue watching netflix", "Continue Lupin")]
    [InlineData("continue watching l", null)]
    [InlineData("continue listening to lupin", null)]
    [InlineData("continue watching checkout", null)]
    [InlineData("resume my podcast hardcore", "Continue Hardcore History")]
    [InlineData("continue the show wed", "Continue Wednesday")]
    [InlineData("continue the podcast lupin", null)]
    public void AStatedRequestLeadsWithWhatEveryWordNames(string text, string? title) {
        var rows = LibraryRows(text);
        if (title is null) Assert.DoesNotContain(rows, row => row.ContinuesMedia);
        else Assert.Equal((title, true), (rows[0].Title, rows[0].ContinuesMedia));
    }

    /// The name people know a site by matches only the address's host: a
    /// page that titles itself after another site is never taken for it,
    /// and the row names the host the page is really on.
    [Fact]
    public void ASiteIsMatchedByItsHostAloneAndTheRowNamesTheHost() {
        var netflix = LibraryRows("continue netflix");
        Assert.Equal(("Continue Lupin", "netflix.com · 23 of 48 min"), (netflix[0].Title, netflix[0].Subtitle));
        Assert.DoesNotContain(netflix, row => row.Title == "Continue Wednesday");
        var wednesday = LibraryRows("continue wednesday");
        Assert.Equal(("Continue Wednesday", "streamz.example · 15 of 50 min"), (wednesday[0].Title, wednesday[0].Subtitle));
        Assert.Equal("Continue Wednesday", LibraryRows("continue streamz")[0].Title);
    }

    /// A word that is the name of a site in the Space's history names that
    /// site. A request made only of such words matches hosts alone, so a page
    /// titled after a site it is not on is never taken for it; a word no
    /// site in history is named by stays an ordinary name, and the row shows
    /// the host the page is really on.
    [Fact]
    public void ARequestMadeOnlyOfSiteNamesMatchesHostsAlone() {
        using var library = new MediaLibrary([
            ("http://127.0.0.1:8080/watch/st", "Netflix", "Stranger Things", "Season 5", true, 1800, 960, 1),
            ("http://127.0.0.1:8080/watch/sh", "Hulu", "Shogun", "Episode 4", true, 3600, 600, 2),
            ("https://www.youtube.com/watch?v=yt", "Clip - YouTube", "Clip", "Channel", true, 600, 100, 3),
        ], visited: ["https://www.netflix.com/browse"]);
        Assert.DoesNotContain(library.Rows("continue netflix"), row => row.ContinuesMedia);
        Assert.DoesNotContain(library.Rows("continue watching netflix"), row => row.ContinuesMedia);
        var stranger = library.Rows("continue stranger things");
        Assert.Equal(("Continue Stranger Things", "127.0.0.1 · 16 of 30 min", true),
            (stranger[0].Title, stranger[0].Subtitle, stranger[0].ContinuesMedia));
        Assert.Equal("Continue Clip", library.Rows("continue watching youtube")[0].Title);
        var hulu = library.Rows("continue hulu");
        Assert.Equal(("Continue Shogun", "127.0.0.1 · 10 of 60 min"), (hulu[0].Title, hulu[0].Subtitle));
    }

    /// A site's name among other words may name the site or be part of the
    /// media's own name, as "Apple News Today" is on a host of its own.
    [Fact]
    public void ASiteNameAmongOtherWordsMayBePartOfTheName() {
        using var library = new MediaLibrary([
            ("https://tv.apple.com/show/severance", "Apple TV+", "Severance", "Season 2", true, 3000, 1200, 1),
            ("https://pods.example/ant", "Pods", "Apple News Today", "Apple News", false, 1200, 300, 2),
        ]);
        Assert.Equal(("Continue Apple News Today", true), (library.Rows("continue apple news today")[0].Title,
            library.Rows("continue apple news today")[0].ContinuesMedia));
        var apple = library.Rows("continue apple");
        Assert.Equal("Continue Severance", apple[0].Title);
        Assert.DoesNotContain(apple, row => row.Title == "Continue Apple News Today");
        Assert.Equal("Continue Apple News Today", library.Rows("continue listening to apple news")[0].Title);
    }

    /// Typed letter by letter, an ordinary search that starts with
    /// "continue" or "resume" never shows a leading media row at any point.
    [Theory]
    [InlineData("continue your spanish lessons online")]
    [InlineData("resume builder free")]
    [InlineData("resume writing tips")]
    [InlineData("continue to checkout")]
    [InlineData("continue education credits")]
    [InlineData("resume the play")]
    [InlineData("continue minutes of meeting")]
    [InlineData("resume.com")]
    public void NoPrefixOfAnOrdinarySearchLeadsWithWhatPlayed(string text) {
        using var library = Library();
        for (int length = 1; length <= text.Length; length++) {
            var rows = library.Rows(text[..length]);
            Assert.False(rows[0].ContinuesMedia, text[..length]);
        }
    }

    /// A request reads the newest 500 things remembered, and nothing older.
    [Fact]
    public void ARequestReadsTheNewestFiveHundredRemembered() {
        using var directory = new StorageDirectory();
        var now = DateTimeOffset.UtcNow;
        var (app, _, _, space, _, window) = StoredBrowsing(directory, new TestClock(now));
        using var disposal = app;
        for (int index = 0; index <= 500; index++) {
            string url = $"https://clips.example/watch/{index}";
            string title = index switch { 499 => "Deep Cut", 500 => "Beyond Reach", _ => $"Clip {index}" };
            var at = now.AddMinutes(-index);
            app.History!.Visit(space, Entry(url, "Clips", at), at);
            app.History.RememberMedia(space, url, title, null, null, isVideo: true, 600, 60, at);
        }
        app.History!.Flush();
        List<PaletteRow> Rows(string text) => [.. app.Query(Asking(window, text)).Groups.SelectMany(group => group.Rows)];
        Assert.Equal("Continue Deep Cut", Rows("continue deep cut")[0].Title);
        Assert.DoesNotContain(Rows("continue beyond reach"), row => row.ContinuesMedia);
    }

    /// Rows for `text` over a library of remembered media, from newest: a
    /// page at streamz.example titled "Netflix", Lupin on Netflix, videos
    /// whose names hold "continue" and "resume", a podcast, a history video,
    /// two shows whose names end words with punctuation, and a finished one.
    private static List<PaletteRow> LibraryRows(string text) {
        using var library = Library();
        return library.Rows(text);
    }

    private static MediaLibrary Library() => new([
        ("https://streamz.example/watch/7", "Netflix", "Wednesday", "Season 1", true, 3000, 900, 0.5),
        ("https://www.netflix.com/watch/1", "Lupin | Netflix", "Lupin", "Part 3", true, 2880, 1380, 1),
        ("https://www.youtube.com/watch?v=sp", "Continue Your Spanish - YouTube", "Continue Your Spanish", "Lingo Daily", true, 1200, 400, 2),
        ("https://www.youtube.com/watch?v=rv", "How to Write a Resume - YouTube", "How to Write a Resume", "Career Coach", true, 900, 300, 3),
        ("https://open.spotify.com/episode/hh", "Spotify", "Hardcore History", "Dan Carlin", false, 18000, 3600, 4),
        ("https://www.youtube.com/watch?v=rome", "The History of Rome in 20 Minutes - YouTube", "The History of Rome in 20 Minutes",
            "Rome Explained", true, 1200, 300, 5),
        ("https://www.usanetwork.com/mr-robot", "USA Network", "Mr. Robot", "Season 2", true, 2700, 1500, 6),
        ("https://www.paramountplus.com/shows/st", "Paramount+", "Star Trek: Discovery", "Season 5", true, 3300, 600, 7),
        ("https://www.youtube.com/watch?v=rb", "Resume Builder Tutorial - YouTube", "Resume Builder", "Office Tips", true, 600, 100, 8),
        ("https://www.youtube.com/watch?v=play", "The Play - YouTube", "The Play", "Stage Door", true, 600, 595, 9),
    ]);

    /// A stored session whose history remembers `played`, each at its page
    /// and so many hours before now, after visits to `visited` that played
    /// nothing, asked by one window.
    private sealed class MediaLibrary : IDisposable {
        private readonly StorageDirectory directory = new();
        private readonly OdeApp app;
        private readonly Guid window;

        public MediaLibrary((string Url, string Page, string Title, string Artist, bool Video, double Duration, double Position,
            double Hours)[] played, string[]? visited = null) {
            var now = DateTimeOffset.UtcNow;
            (app, var engine, var workspace, var space, var page, window) = StoredBrowsing(directory, new TestClock(now));
            foreach (string url in visited ?? []) Browse(app, engine, page, url, "Visited");
            foreach (var media in played.Reverse()) {
                Browse(app, engine, page, media.Url, media.Page);
                app.Send(new RememberMediaPlayback(workspace, space, TabOf(app, workspace, space), media.Url, media.Title, media.Artist, null,
                    media.Video, media.Duration, media.Position, now.AddHours(-media.Hours)));
            }
            app.History!.Flush();
        }

        public List<PaletteRow> Rows(string text) => [.. app.Query(Asking(window, text)).Groups.SelectMany(group => group.Rows)];

        public void Dispose() {
            app.Dispose();
            directory.Dispose();
        }
    }

    /// The rows the Command Bar shows for `text` over a stored session whose
    /// history remembers, unless `remembered` is false, a video named Lupin
    /// played 23 of 48 minutes an hour ago, untitled audio before it, a
    /// podcast two days ago and a finished video.
    private static List<PaletteRow> MediaRows(string text, bool remembered = true) {
        using var directory = new StorageDirectory();
        var now = DateTimeOffset.UtcNow;
        var (app, engine, workspace, space, page, window) = StoredBrowsing(directory, new TestClock(now));
        using var disposal = app;
        (string Url, string Page, string? Title, string? Artist, bool? Video, double Duration, double Position, DateTimeOffset At)[] played = [
            ("https://video.example/watch/finished", "Video", "Finished", null, true, 600, 590, now.AddMinutes(-10)),
            ("https://video.example/watch/lupin", "Video", "Lupin", "Part 3", true, 2880, 1380, now.AddHours(-1)),
            ("https://audio.example/listen/7", "Audio", null, null, false, 1800, 300, now.AddHours(-2)),
            ("https://pods.example/episode/9", "Pods", "Hardcore History", "Dan Carlin", false, 18000, 3600, now.AddDays(-2)),
        ];
        foreach (var media in played) {
            Browse(app, engine, page, media.Url, media.Page);
            if (remembered)
                app.Send(new RememberMediaPlayback(workspace, space, TabOf(app, workspace, space), media.Url, media.Title, media.Artist, null,
                    media.Video, media.Duration, media.Position, media.At));
        }
        app.History!.Flush();
        var answer = app.Query(Asking(window, text));
        return [.. answer.Groups.SelectMany(group => group.Rows)];
    }

    #endregion

    #region Actions - Where what played is kept

    [Fact]
    public void WhatPlayedIsKeptOnlyWhereAVisitOfTheTabsPageWouldBeRecorded() {
        using var directory = new StorageDirectory();
        var (app, engine, workspace, space, page, _) = StoredBrowsing(directory);
        using var disposal = app;
        Browse(app, engine, page, "https://video.example/watch/1", "Video Site");
        string url = app.Workspace(workspace).Current.Space(space)!.History[0].Url;
        var tab = TabOf(app, workspace, space);
        string[] Kept() {
            app.History!.Flush();
            return [.. app.History.PlayedMedia(space, 10).Select(media => media.Title ?? "")];
        }

        // A tab the Space does not hold, as a Blank Window's, keeps nothing,
        // and neither does the Blank Window's own workspace.
        var source = app.Workspace(workspace).Current.Spaces.Single(candidate => candidate.Id == space);
        var blank = TestWorkspaces.Opened(app.Send(new BorrowSpace(workspace, space, source.ProfileId)));
        app.Send(new RememberMediaPlayback(workspace, space, Guid.NewGuid(), url, "Blank", null, null, true, 2880, 600, Morning));
        app.Send(new RememberMediaPlayback(blank, space, tab, url, "Borrowed", null, null, true, 2880, 600, Morning));
        Assert.Empty(Kept());

        app.Send(new RememberMediaPlayback(workspace, space, tab, url, "Lupin", null, null, true, 2880, 600, Morning));
        Assert.Equal(["Lupin"], Kept());

        // Closing a tab saves where it stopped, which arrives once the tab is
        // archived.
        var closing = Guid.NewGuid();
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        app.Send(new OpenTab(workspace, window, space, closing, new TabContent(url, null, "Video Site"), TabPlacement.Current, null,
            Shows: false));
        app.Send(new CloseTab(workspace, window, space, closing));
        Assert.Contains(app.Workspace(workspace).Current.Space(space)!.ArchivedTabs, archived => archived.Tab.Id == closing);
        app.Send(new RememberMediaPlayback(workspace, space, closing, url, "Closed", null, null, true, 2880, 700, Morning.AddMinutes(1)));
        Assert.Equal(["Closed"], Kept());

        // A locked Space records no visit and keeps nothing that played.
        app.Send(new SetSpaceAccess(workspace, space, SpaceAccessPolicy.DeviceOwnerAuthentication));
        app.Send(new RememberMediaPlayback(workspace, space, tab, url, "Locked", null, null, true, 2880, 900, Morning.AddHours(1)));
        Assert.Equal(["Closed"], Kept());
    }

    [Fact]
    public void ABlankWindowsCommandBarOffersNothingThatPlayed() {
        using var directory = new StorageDirectory();
        var (app, engine, workspace, space, page, window) = StoredBrowsing(directory, new TestClock(DateTimeOffset.UtcNow));
        using var disposal = app;
        Browse(app, engine, page, "https://video.example/watch/1", "Video Site");
        string url = app.Workspace(workspace).Current.Space(space)!.History[0].Url;
        app.Send(new RememberMediaPlayback(workspace, space, TabOf(app, workspace, space), url, "Lupin", null, null, true, 2880, 600,
            DateTimeOffset.UtcNow));
        app.History!.Flush();
        Assert.Contains(app.Query(Asking(window, "continue watching")).Groups.SelectMany(group => group.Rows), row => row.ContinuesMedia);

        var source = app.Workspace(workspace).Current.Spaces.Single(candidate => candidate.Id == space);
        var blank = TestWorkspaces.Opened(app.Send(new BorrowSpace(workspace, space, source.ProfileId)));
        var blankWindow = Guid.NewGuid();
        app.Send(new OpenWindow(blankWindow, blank, Saved: false, null, null, [], RestoresTabs: true));
        Assert.DoesNotContain(app.Query(Asking(blankWindow, "continue watching")).Groups.SelectMany(group => group.Rows),
            row => row.ContinuesMedia);
    }

    [Fact]
    public void ARowForAPageOpenInAnotherTabSwitchesToThatTab() {
        using var directory = new StorageDirectory();
        var now = DateTimeOffset.UtcNow;
        var (app, engine, workspace, space, page, window) = StoredBrowsing(directory, new TestClock(now));
        using var disposal = app;
        const string Address = "https://video.example/watch/open";
        var playing = Guid.NewGuid();
        app.Send(new OpenTab(workspace, window, space, playing, new TabContent(Address, null, "Night Train"), TabPlacement.Current, null,
            Shows: false));
        Browse(app, engine, page, Address, "Night Train");
        var shown = TabOf(app, workspace, space);
        app.Send(new ShowTab(window, space, shown));
        app.Send(new RememberMediaPlayback(workspace, space, playing, Address, "Night Train", null, null, true, 1800, 1380, now));
        app.History!.Flush();

        var lead = app.Query(Asking(window, "continue watching")).Groups.SelectMany(group => group.Rows).First();
        Assert.Equal((PaletteRowKind.Tab, playing, true, "Continue Night Train"), (lead.Kind, lead.TabId, lead.ContinuesMedia, lead.Title));
    }

    [Fact]
    public void WhatATabPlaysNowLeadsThePlainPhrases() {
        using var directory = new StorageDirectory();
        var now = DateTimeOffset.UtcNow;
        var (app, engine, workspace, space, page, window) = StoredBrowsing(directory, new TestClock(now));
        using var disposal = app;
        const string Playing = "https://video.example/watch/playing", Newer = "https://video.example/watch/newer";
        var (tab, tabPage) = (Guid.NewGuid(), Guid.NewGuid());
        app.Send(new OpenTab(workspace, window, space, tab, new TabContent(Playing, null, "Night Train"), TabPlacement.Current, null,
            Shows: false));
        app.Send(new OpenPage(tabPage, workspace, space, tab, window));
        app.Report(engine, new PageCreated(tabPage));
        Browse(app, engine, page, Playing, "Night Train");
        Browse(app, engine, page, Newer, "Quiet Hours");
        app.Send(new RememberMediaPlayback(workspace, space, tab, Playing, "Night Train", null, null, true, 1800, 1380, now.AddHours(-2)));
        app.Send(new RememberMediaPlayback(workspace, space, TabOf(app, workspace, space), Newer, "Quiet Hours", null, null, true, 1800,
            600, now.AddHours(-1)));
        app.Send(new ShowTab(window, space, TabOf(app, workspace, space)));
        app.History!.Flush();
        PaletteRow Lead(string text) => app.Query(Asking(window, text)).Groups.SelectMany(group => group.Rows).First();

        Assert.Equal("Continue Quiet Hours", Lead("continue watching").Title);
        app.Report(engine, new PageStateChanged(tabPage, Showing(Playing) with { Media = PageMediaActivity.Playing }));
        app.Drain();
        var lead = Lead("continue watching");
        Assert.Equal((PaletteRowKind.Tab, tab, "Continue Night Train"), (lead.Kind, lead.TabId, lead.Title));
        // A request that names something still goes by its name.
        Assert.Equal("Continue Quiet Hours", Lead("continue quiet hours").Title);
    }

    [Fact]
    public void PickingWhatPlayedIsNeverLearned() {
        using var directory = new StorageDirectory();
        var now = DateTimeOffset.UtcNow;
        var (app, engine, workspace, space, page, window) = StoredBrowsing(directory, new TestClock(now));
        using var disposal = app;
        Browse(app, engine, page, "https://video.example/watch/lupin", "Video");
        app.Send(new RememberMediaPlayback(workspace, space, TabOf(app, workspace, space), "https://video.example/watch/lupin", "Lupin",
            null, null, true, 2880, 600, now));
        app.History!.Flush();

        var played = app.Query(Asking(window, "continue lupin")).Groups.SelectMany(group => group.Rows).First(row => row.ContinuesMedia);
        app.Send(new RecordPaletteChoice(window, "continue lupin", played));
        Assert.Empty(app.Device.MemoryOf(space).Choices);

        // The same page picked as history is learned, as any pick is.
        var visited = app.Query(Asking(window, "video")).Groups.SelectMany(group => group.Rows).First(row => row.Kind == PaletteRowKind.History);
        app.Send(new RecordPaletteChoice(window, "video", visited));
        Assert.NotEmpty(app.Device.MemoryOf(space).Choices);
    }

    [Fact]
    public void RemovingATimeRangeRemovesWhatPlayedInItWhileThePageStays() {
        using var directory = new StorageDirectory();
        var space = Guid.NewGuid();
        using var store = OpenHistory(directory);
        const string Inside = "https://video.example/inside", Outside = "https://video.example/outside";
        foreach (string url in (string[])[Inside, Outside]) {
            store.Visit(space, Entry(url, "Page", Morning), Morning);
            store.Visit(space, Entry(url, "Page", Morning), Morning.AddHours(3));
        }
        store.RememberMedia(space, Inside, "Inside", null, null, isVideo: true, 600, 60, Morning.AddHours(1));
        store.RememberMedia(space, Outside, "Outside", null, null, isVideo: true, 600, 60, Morning.AddHours(2));

        store.RemoveVisits(space, Morning.AddMinutes(50), Morning.AddMinutes(70));
        store.Flush();
        Assert.Equal(["Outside"], store.PlayedMedia(space, 10).Select(media => media.Title));
        Assert.Equal(2, store.Places(space, before: null, limit: 10).Places.Count);
    }

    [Fact]
    public void DeletingASpaceRemovesWhatItPlayed() {
        using var directory = new StorageDirectory();
        var fixture = SavedSession();
        WriteStoredFile(directory.File, fixture.Document["session"]!.AsObject(), journal: null);
        using var app = new OdeApp(new AppConfiguration(directory.Path, DevicePlatform.Desktop), new TestClock(DateTimeOffset.UtcNow),
            new TestIds());
        var binding = new RecordingEngine();
        var engine = app.RegisterEngine(new EngineRegistration(EngineKind.WebKit, EngineCapability.Required, IsDefault: true), binding.Run);
        var workspace = TestWorkspaces.OpenStored(app).Workspace;
        var window = Guid.NewGuid();
        app.Send(new OpenWindow(window, workspace, Saved: false, null, null, [], RestoresTabs: true));
        var second = Guid.NewGuid();
        app.Send(new CreateSpace(workspace, window, second));
        const string Address = "https://video.example/watch/second";
        app.History!.Visit(second, Entry(Address, "Second", Morning), Morning);
        app.History.RememberMedia(second, Address, "Second", null, null, isVideo: true, 600, 60, Morning);
        app.History.Flush();
        Assert.Single(app.History.PlayedMedia(second, 10));

        var operation = Guid.NewGuid();
        app.Send(new BeginDeletingSpace(workspace, window, second, operation));
        app.Send(new DeleteProfileData(Guid.NewGuid(), app.Workspace(workspace).Current.Space(second)!.ProfileId, Ephemeral: false));
        app.Report(engine, new DataErased(binding.Commands.OfType<EraseProfileData>().Last().ErasureId, Erased: true));
        app.Drain();
        app.Send(new FinishDeletingSpace(workspace, window, second, operation));
        app.History.Flush();
        Assert.Empty(app.History.PlayedMedia(second, 10));
        Assert.NotNull(app.Workspace(workspace).Current.Space(fixture.Space));
    }

    [Fact]
    public void ASaveOnItsWayWhenTheSwitchTurnsOffIsNotKept() {
        using var directory = new StorageDirectory();
        var (app, engine, workspace, space, page, _) = StoredBrowsing(directory);
        using var disposal = app;
        Browse(app, engine, page, "https://video.example/watch/1", "Video Site");
        string url = app.Workspace(workspace).Current.Space(space)!.History[0].Url;
        var preferences = app.Workspace(workspace).Current.AppPreferences ?? AppPreferences.Default;

        // The save is queued for the history file and the switch turns off
        // before it is written: what it wrote is forgotten after it.
        app.Send(new RememberMediaPlayback(workspace, space, TabOf(app, workspace, space), url, "Lupin", null, null, true, 2880, 600, Morning));
        app.Send(new SetAppPreferences(workspace, preferences with { RemembersMedia = false }));
        app.History!.Flush();
        Assert.Empty(app.History.PlayedMedia(space, 10));
    }

    [Fact]
    public void TheHistoryListShowsWhereWhatAPagePlayedStood() {
        using var directory = new StorageDirectory();
        var (app, engine, workspace, space, page, _) = StoredBrowsing(directory);
        using var disposal = app;
        Browse(app, engine, page, "https://video.example/watch/1", "Video Site");
        Browse(app, engine, page, "https://news.example/today", "Today");
        app.Send(new RememberMediaPlayback(workspace, space, TabOf(app, workspace, space), "https://video.example/watch/1", "Lupin", null,
            null, true, 2880, 1380, DateTimeOffset.UtcNow));
        app.History!.Flush();

        var places = app.Query(new HistoryList(workspace, space, "", Before: null, 10)).Places;
        Assert.Equal(new PlayedProgress(1380, 2880), places.Single(place => place.Url == "https://video.example/watch/1").Played);
        Assert.Null(places.Single(place => place.Url == "https://news.example/today").Played);
        Assert.Equal(new PlayedProgress(1380, 2880),
            Assert.Single(app.Query(new HistoryList(workspace, space, "video", Before: null, 10)).Places).Played);
    }

    [Fact]
    public void ASubSpaceListsItsGroupsHistory() {
        using var directory = new StorageDirectory();
        var (app, workspace, primary, subSpace) = SubSpaceBrowsing(directory);
        using var disposal = app;
        Assert.Contains("https://clips.example/watch/1", Listed(app, workspace, primary).Places.Select(place => place.Url));
        Assert.Equal(Listed(app, workspace, primary).Places.Select(place => place.Url),
            Listed(app, workspace, subSpace).Places.Select(place => place.Url));
    }

    [Fact]
    public void RemovingASiteFromASubSpaceRemovesItFromItsGroup() {
        using var directory = new StorageDirectory();
        var (app, workspace, primary, subSpace) = SubSpaceBrowsing(directory);
        using var disposal = app;
        app.Send(new RemoveHistorySite(workspace, subSpace, "https://clips.example/watch/1"));
        Assert.DoesNotContain(Listed(app, workspace, primary).Places, place => place.Url.Contains("clips.example"));
        Assert.DoesNotContain(app.Workspace(workspace).Current.Space(primary)!.History, entry => entry.Url.Contains("clips.example"));
        Assert.Empty(app.History!.PlayedMedia(primary, 10));
        Assert.Contains(Listed(app, workspace, primary).Places, place => place.Url == "https://news.example/today");
    }

    /// A stored session whose Space has a Sub-Space whose page visited a
    /// video page that played, and whose own page visited a news page.
    private static (OdeApp App, Guid Workspace, Guid Primary, Guid SubSpace) SubSpaceBrowsing(StorageDirectory directory) {
        var (app, engine, workspace, primary, page, window) = StoredBrowsing(directory, new TestClock(DateTimeOffset.UtcNow));
        var subSpace = Guid.NewGuid();
        app.Send(new AddSubSpace(workspace, window, subSpace, primary));
        var subPage = Guid.NewGuid();
        app.Send(new OpenPage(subPage, workspace, subSpace, null, window));
        app.Report(engine, new PageCreated(subPage));
        Browse(app, engine, subPage, "https://clips.example/watch/1", "Clips");
        Browse(app, engine, page, "https://news.example/today", "Today");
        app.Send(new RememberMediaPlayback(workspace, primary, TabOf(app, workspace, primary), "https://clips.example/watch/1", "Clip",
            null, null, true, 600, 60, DateTimeOffset.UtcNow));
        app.History!.Flush();
        return (app, workspace, primary, subSpace);
    }

    [Fact]
    public void FirstPersonTemporalRecallFindsMediaPlayedInThatWindowWithoutHijackingSearches() {
        using var directory = new StorageDirectory();
        var now = new DateTimeOffset(2026, 12, 8, 18, 0, 0, TimeSpan.Zero);
        var twoDaysAgo = now.AddDays(-2);
        var fiveDaysAgo = now.AddDays(-5);
        var (app, engine, workspace, space, page, window) = StoredBrowsing(directory, new TestClock(now));
        using var disposal = app;
        Browse(app, engine, page, "https://youtube.com/watch?v=funny1", "Backyard Submarine");
        Browse(app, engine, page, "https://youtube.com/watch?v=older", "Older Talk");
        Browse(app, engine, page, "https://podcasts.example/ep/9", "Hardcore History");
        var tab = TabOf(app, workspace, space);
        app.Send(new RememberMediaPlayback(workspace, space, tab, "https://youtube.com/watch?v=funny1", "Backyard Submarine", null,
            null, IsVideo: true, 420, 420, twoDaysAgo));
        app.Send(new RememberMediaPlayback(workspace, space, tab, "https://youtube.com/watch?v=older", "Older Talk", null,
            null, IsVideo: true, 900, 900, fiveDaysAgo));
        app.Send(new RememberMediaPlayback(workspace, space, tab, "https://podcasts.example/ep/9", "Hardcore History", null,
            null, IsVideo: false, 3600, 1800, twoDaysAgo));
        app.History!.Flush();

        var recalled = app.Query(new PaletteSuggestions(window, "pull up that funny video i watched 2 days ago", [], [], [], null, null, true, null));
        var lead = recalled.Groups[0].Rows[0];
        Assert.Equal("Backyard Submarine", lead.Title);
        Assert.Equal("https://youtube.com/watch?v=funny1", lead.Address);
        Assert.True(lead.ContinuesMedia);

        var podcast = app.Query(new PaletteSuggestions(window, "podcast i listened to two days ago", [], [], [], null, null, true, null));
        Assert.Equal("Hardcore History", podcast.Groups[0].Rows[0].Title);

        var ordinarySearch = app.Query(new PaletteSuggestions(window, "best funny video 2 days ago", [], [], [], null, null, true, null));
        Assert.Equal(PaletteRowKind.Search, ordinarySearch.Groups[0].Rows[0].Kind);
    }

    /// The first tab `space` holds in `workspace`.
    private static Guid TabOf(OdeApp app, Guid workspace, Guid space) => app.Workspace(workspace).Current.Space(space)!.Tabs[0].Id;

    #endregion
}
