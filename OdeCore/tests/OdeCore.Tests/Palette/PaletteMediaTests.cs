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
        app.Send(new RememberMediaPlayback(workspace, space, url, "Lupin", null, null, IsVideo: true, 2880, 600, Morning));
        app.Send(new RememberMediaPlayback(workspace, Guid.NewGuid(), url, "Elsewhere", null, null, IsVideo: true, 2880, 600, Morning));
        app.History!.Flush();
        Assert.Equal("Lupin", Assert.Single(app.History.PlayedMedia(space, 10)).Title);

        // A private window's Spaces are not the persistent session's.
        var privateWorkspace = TestWorkspaces.Open(app, SavedSession().Document["session"]!.DeepClone(), WorkspaceKind.Private);
        var privateSpace = app.Workspace(privateWorkspace).Current.Spaces[0].Id;
        app.Send(new RememberMediaPlayback(privateWorkspace, privateSpace, url, "Private", null, null, IsVideo: true, 2880, 600, Morning.AddHours(1)));
        app.History.Flush();
        Assert.Equal("Lupin", Assert.Single(app.History.PlayedMedia(space, 10)).Title);
        Assert.Empty(app.History.PlayedMedia(privateSpace, 10));

        var preferences = app.Workspace(workspace).Current.AppPreferences ?? AppPreferences.Default;
        Assert.True(preferences.RemembersMedia);
        app.Send(new SetAppPreferences(workspace, preferences with { RemembersMedia = false }));
        app.Send(new RememberMediaPlayback(workspace, space, url, "After", null, null, IsVideo: true, 2880, 700, Morning.AddHours(2)));
        app.History.Flush();
        Assert.Empty(app.History.PlayedMedia(space, 10));

        app.Send(new SetAppPreferences(workspace, preferences with { RemembersMedia = true }));
        app.Send(new RememberMediaPlayback(workspace, space, url, "Again", null, null, IsVideo: true, 2880, 700, Morning.AddHours(3)));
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
    public void APhraseThatAsksToGoBackNamesTheKindItAsksFor(string text, bool? kind) {
        var request = Assert.IsType<MediaRequest>(MediaRequest.Of(text));
        Assert.Equal((kind, 0), (request.Kind, request.Words.Count));
    }

    [Theory]
    [InlineData("continue lupin", "lupin")]
    [InlineData("resume netflix", "netflix")]
    [InlineData("continue watching the office", "office")]
    [InlineData("resume listening to hardcore history", "hardcore history")]
    public void ContinueOrResumeAndWordsNameWhatToGoBackTo(string text, string words) =>
        Assert.Equal(words, string.Join(' ', Assert.IsType<MediaRequest>(MediaRequest.Of(text)).Words));

    [Fact]
    public void TheLastRememberedMediaThatTheTextNamesLeads() {
        var rows = MediaRows("continue watching");
        Assert.Equal(("Continue Lupin", PaletteRowKind.History, true), (rows[0].Title, rows[0].Kind, rows[0].ContinuesMedia));
        Assert.Equal("https://video.example/watch/lupin", rows[0].Address);
        Assert.Equal("Continue Lupin", MediaRows("continue lupin")[0].Title);
        Assert.Equal("Continue Lupin", MediaRows("resume video")[0].Title);
        Assert.Equal("Continue listening", MediaRows("continue listening")[0].Title);
        Assert.Equal("Continue Hardcore History", MediaRows("resume hardcore")[0].Title);
        Assert.Equal(["Continue listening", "Continue Hardcore History"],
            MediaRows("resume my podcast").Where(row => row.ContinuesMedia).Select(row => row.Title));
    }

    [Fact]
    public void RowsGoNewestFirstLeaveOutFinishedMediaAndNameWhereItStands() {
        var rows = MediaRows("continue playing").Where(row => row.ContinuesMedia).ToList();
        Assert.Equal(["Continue Lupin", "Continue listening", "Continue Hardcore History"], rows.Select(row => row.Title));
        Assert.Equal("Video · 23 of 48 min", rows[0].Subtitle);
        Assert.StartsWith("Audio · ", rows[1].Subtitle, StringComparison.Ordinal);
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
        Assert.Equal("Netflix", MediaFinder.SiteName(netflix));
        Assert.Equal("Netflix · today", MediaFinder.Subtitle(netflix, now, TimeZoneInfo.Utc));
        Assert.Equal("Continue watching", MediaFinder.Title(netflix));
        Assert.Equal("Netflix", MediaFinder.SiteName(netflix with { PageTitle = "Lupin | Netflix", Title = "Lupin" }));
        Assert.Equal("127.0.0.1", MediaFinder.SiteName(netflix with { Url = "http://127.0.0.1:8080/a", PageTitle = "" }));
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
                app.Send(new RememberMediaPlayback(workspace, space, media.Url, media.Title, media.Artist, null, media.Video, media.Duration,
                    media.Position, media.At));
        }
        app.History!.Flush();
        var answer = app.Query(Asking(window, text));
        return [.. answer.Groups.SelectMany(group => group.Rows)];
    }

    #endregion
}
