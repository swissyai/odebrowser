using System.Diagnostics;
using System.Text.Json.Nodes;

using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;
using Xunit.Abstractions;

namespace OdeCore.Tests;

/// End-to-end Core behavioral, privacy, authorization, activation, and latency
/// coverage for local-first natural-language Command Bar requests.
public sealed class PaletteLocalIntentTests(ITestOutputHelper output) {
    #region Static Variables

    private static readonly TimeZoneInfo Eastern =
        TimeZoneInfo.CreateCustomTimeZone("Test-5", TimeSpan.FromHours(-5), "Test-5", "Test-5");

    // 2026-12-18 14:30 local (UTC-5) = 2026-12-18 19:30 UTC.
    private static readonly DateTimeOffset Now = new(2026, 12, 18, 19, 30, 0, TimeSpan.Zero);

    #endregion

    #region Actions - Request 1: Conversational local re-finding

    [Theory]
    [InlineData("That paper about human learning with AI")]
    [InlineData("the paper on human learning with ai")]
    [InlineData("article about human learning and ai")]
    [InlineData("find that pdf on human learning with ai")]
    public void Request1FindsLocalPaperWithEvidenceAndReturnsToExistingTab(string query) {
        var paperTabId = Guid.NewGuid();
        var otherTabId = Guid.NewGuid();
        var shownTabId = Guid.NewGuid();
        var space = BuildSpace(
            name: "Research",
            tabs: [
                TabJson(shownTabId, "Start Page", null, "current", Now),
                TabJson(paperTabId, "How Humans Learn with AI Systems", "https://arxiv.org/pdf/2604.01822", "current", Now.AddHours(-2)),
                TabJson(otherTabId, "AI Weekly Newsletter", "https://news.example/ai-weekly", "current", Now.AddMinutes(-30)),
            ],
            history: [
                HistoryJson("https://arxiv.org/pdf/2604.01822", "How Humans Learn with AI Systems", Now.AddHours(-2)),
                HistoryJson("https://bio.example/human-anatomy", "Human Anatomy Reference", Now.AddHours(-3)),
                HistoryJson("https://news.example/ai-weekly", "AI Weekly Newsletter", Now.AddMinutes(-30)),
            ]);

        var answer = AnswerWithSuggestionsAndWebEnabled(space, shownTabId, [], query);
        var lead = FirstRow(answer);

        Assert.Equal(PaletteRowKind.Tab, lead.Kind);
        Assert.Equal(paperTabId, lead.TabId);
        Assert.Contains("arxiv.org", lead.Subtitle, StringComparison.OrdinalIgnoreCase);
        Assert.True(lead.KeepsDetail);
        Assert.DoesNotContain(AllRows(answer), row => row.TabId == otherTabId || row.Address?.Contains("bio.example") == true);
        AssertPrivate(answer);
    }

    [Fact]
    public void Request1NeverInventsMatchesWhenNothingMatchesLocally() {
        var shownTabId = Guid.NewGuid();
        var space = BuildSpace(
            name: "Research",
            tabs: [
                TabJson(shownTabId, "Notes", "https://notes.example/today", "current", Now),
                TabJson(Guid.NewGuid(), "AI Weekly News", "https://news.example/ai", "current", Now.AddHours(-1)),
            ],
            history: [
                HistoryJson("https://recipes.example/pasta", "Simple Pasta Recipe", Now.AddHours(-2)),
            ]);

        var answer = AnswerWithSuggestionsAndWebEnabled(space, shownTabId, [], "That paper about human learning with AI");
        var first = FirstRow(answer);

        Assert.Equal(PaletteRowKind.Card, first.Kind);
        Assert.Equal(PaletteCardKind.LocalNote, first.Card?.Kind);
        Assert.Contains("No matching", first.Title, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain(AllRows(answer), row => row.Kind is var kind && (kind == PaletteRowKind.Tab || kind == PaletteRowKind.History));
        AssertPrivate(answer);
    }

    #endregion

    #region Actions - Request 2: Time windows & documentation

    [Theory]
    [InlineData("The documentation I was reading before lunch")]
    [InlineData("docs I read this morning")]
    [InlineData("the reference guide I checked before noon")]
    public void Request2FindsInWindowDocumentationWithLocalTimeEvidence(string query) {
        var shownTabId = Guid.NewGuid();
        var morningDocTabId = Guid.NewGuid();
        var morningHistoryDocId = Guid.NewGuid();
        var afterLunchDocId = Guid.NewGuid();
        // Local time is 14:30 (-5). 11:15 local = 16:15 UTC; 10:20 local = 15:20 UTC; 13:45 local = 18:45 UTC.
        var at1115 = new DateTimeOffset(2026, 12, 18, 16, 15, 0, TimeSpan.Zero);
        var at1020 = new DateTimeOffset(2026, 12, 18, 15, 20, 0, TimeSpan.Zero);
        var at1130 = new DateTimeOffset(2026, 12, 18, 16, 30, 0, TimeSpan.Zero);
        var at1345 = new DateTimeOffset(2026, 12, 18, 18, 45, 0, TimeSpan.Zero);

        var space = BuildSpace(
            name: "Engineering",
            tabs: [
                TabJson(shownTabId, "Ode PR", "https://github.com/ode/ode/pull/1", "current", Now),
                TabJson(morningDocTabId, "Concurrency — Swift", "https://docs.swift.org/swift-book/concurrency/", "current", at1115),
            ],
            history: [
                HistoryJson("https://docs.swift.org/swift-book/concurrency/", "Concurrency — Swift", at1115),
                HistoryJson("https://developer.apple.com/documentation/foundation/urlsession", "URLSession Reference", at1020, morningHistoryDocId),
                HistoryJson("https://bistro.example/lunch-menu", "Bistro Lunch Menu", at1130),
                HistoryJson("https://www.postgresql.org/docs/17/", "PostgreSQL 17 Documentation", at1345, afterLunchDocId),
            ]);

        var answer = AnswerWithSuggestionsAndWebEnabled(space, shownTabId, [], query);
        var rows = AllRows(answer);
        var lead = FirstRow(answer);

        Assert.Equal(PaletteRowKind.Tab, lead.Kind);
        Assert.Equal(morningDocTabId, lead.TabId);
        Assert.Contains("docs.swift.org", lead.Subtitle, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("11:15 AM", lead.Subtitle, StringComparison.OrdinalIgnoreCase);
        Assert.Contains(rows, row => row.Kind == PaletteRowKind.History && row.SubjectId == morningHistoryDocId
            && row.Subtitle.Contains("10:20 AM", StringComparison.OrdinalIgnoreCase));
        Assert.DoesNotContain(rows, row => row.SubjectId == afterLunchDocId);
        Assert.DoesNotContain(rows, row => row.Address?.Contains("bistro.example") == true);
        AssertPrivate(answer);
    }

    [Fact]
    public void Request2ReturnsHonestFallbackWhenNoDocumentationWasReadInWindow() {
        var shownTabId = Guid.NewGuid();
        var yesterday = Now.AddDays(-1);
        var space = BuildSpace(
            name: "Engineering",
            tabs: [TabJson(shownTabId, "Mail", "https://mail.example/inbox", "current", Now)],
            history: [HistoryJson("https://docs.swift.org/swift-book/", "Swift Docs", yesterday)]);

        var answer = AnswerWithSuggestionsAndWebEnabled(space, shownTabId, [], "The documentation I was reading before lunch");
        var first = FirstRow(answer);

        Assert.Equal(PaletteRowKind.Card, first.Kind);
        Assert.Equal(PaletteCardKind.LocalNote, first.Card?.Kind);
        Assert.Contains("before lunch", first.Title, StringComparison.OrdinalIgnoreCase);
        AssertPrivate(answer);
    }

    #endregion

    #region Actions - Request 3: Project recovery & reversible restore

    [Theory]
    [InlineData("Bring back everything I was working on for Turner")]
    [InlineData("reopen my Turner tabs")]
    [InlineData("restore everything for Turner")]
    [InlineData("pull up my Turner work")]
    public void Request3PreviewsAndAtomicallyRestoresProjectContext(string query) {
        var spaceId = Guid.NewGuid();
        var shownId = Guid.NewGuid();
        var openTurnerId = Guid.NewGuid();
        var archivedTurner1 = Guid.NewGuid();
        var archivedTurner2 = Guid.NewGuid();
        var unrelatedArchived = Guid.NewGuid();

        var session = SessionJson(BuildSpaceJson(
            id: spaceId,
            name: "Work",
            tabs: [
                TabJson(shownId, "Inbox", "https://mail.example/inbox", "current", Now),
                TabJson(openTurnerId, "Turner Launch Plan", "https://turner.example/plan", "current", Now.AddHours(-1)),
            ],
            archivedTabs: [
                ArchivedJson(archivedTurner1, "Turner Budget Sheet", "https://docs.turner.example/budget", Now.AddHours(-2)),
                ArchivedJson(archivedTurner2, "Turner API Spec", "https://api.turner.example/spec", Now.AddHours(-3)),
                ArchivedJson(unrelatedArchived, "Weekend Hiking Trail", "https://trails.example/ridge", Now.AddHours(-2)),
            ],
            history: [
                HistoryJson("https://turner.example/plan", "Turner Launch Plan", Now.AddHours(-1)),
                HistoryJson("https://notes.example/turner-kickoff", "Turner Kickoff Notes", Now.AddHours(-4)),
            ]));
        session["spaces"]![0]!["browsingPreferences"]!["searchSuggestionsEnabled"] = true;

        using var device = new LocalTestApp(session);
        var defaults = AppPreferences.Default;
        device.Send(new SetAppPreferences(device.WorkspaceId, defaults with {
            Palette = defaults.Palette with {
                Sources = [.. defaults.Palette.Sources.Select(choice => choice.Source == PaletteSource.ArchivedTabs
                    ? choice with { IsEnabled = true } : choice)],
            },
        }));
        var window = device.Open(spaceId, shownId);
        var answer = device.Query(new PaletteSuggestions(window, query, [], [], [], Provider: null, Scope: null,
            AllowsCompletion: true, Pasteboard: null));

        AssertPrivate(answer);
        var lead = Confirmable(answer, PaletteRowKind.RestoreSet);
        Assert.NotNull(lead.BatchAction);
        Assert.Equal(2, lead.BatchAction!.TabIds.Count);
        Assert.Contains(archivedTurner1, lead.BatchAction.TabIds);
        Assert.Contains(archivedTurner2, lead.BatchAction.TabIds);
        Assert.DoesNotContain(unrelatedArchived, lead.BatchAction.TabIds);
        Assert.Single(lead.BatchAction.Addresses);
        Assert.Equal("https://notes.example/turner-kickoff", lead.BatchAction.Addresses[0]);
        Assert.Equal(1, lead.BatchAction.AlreadyOpenCount);

        // Typing did NOT mutate session state.
        Assert.Equal(2, device.Session.Spaces[0].Tabs.Count);
        Assert.Equal(3, device.Session.Spaces[0].ArchivedTabs.Count);

        // Activating RestoreTabSet restores archived tabs + opens history URL atomically without duplicating open Turner tab.
        var openedHistoryTabId = Guid.NewGuid();
        device.Send(new RestoreTabSet(device.WorkspaceId, window, spaceId,
            lead.BatchAction.TabIds, lead.BatchAction.Addresses, [openedHistoryTabId], []));

        var afterRestore = device.Session.Spaces[0];
        Assert.Equal(5, afterRestore.Tabs.Count);
        Assert.Contains(afterRestore.Tabs, tab => tab.Id == archivedTurner1);
        Assert.Contains(afterRestore.Tabs, tab => tab.Id == archivedTurner2);
        Assert.Contains(afterRestore.Tabs, tab => tab.Id == openedHistoryTabId);
        Assert.Single(afterRestore.ArchivedTabs);
        Assert.Equal(unrelatedArchived, afterRestore.ArchivedTabs[0].Tab.Id);

        // Reversible via ArchiveTabs undo.
        device.Send(new ArchiveTabs(device.WorkspaceId, window, spaceId, [archivedTurner1, archivedTurner2, openedHistoryTabId]));
        var afterUndo = device.Session.Spaces[0];
        Assert.Equal(2, afterUndo.Tabs.Count);
    }

    [Fact]
    public void Request3AsksForChoiceWhenNoTopicIsNamedAndReturnsFallbackForUnknownProject() {
        var shownId = Guid.NewGuid();
        var batch1Time = Now.AddHours(-1);
        var batch2Time = Now.AddHours(-5);
        var space = BuildSpace(
            name: "Work",
            tabs: [TabJson(shownId, "Home", "https://work.example", "current", Now)],
            archivedTabs: [
                ArchivedJson(Guid.NewGuid(), "Turner Specs", "https://turner.example/specs", batch1Time),
                ArchivedJson(Guid.NewGuid(), "Turner Pricing", "https://turner.example/pricing", batch1Time),
                ArchivedJson(Guid.NewGuid(), "Atlas Notes", "https://atlas.example/notes", batch2Time),
            ]);

        var ambiguous = AnswerWithSuggestionsAndWebEnabled(space, shownId, [], "Bring back everything I was working on");
        Assert.Equal(PaletteCardKind.LocalNote, FirstRow(ambiguous).Card?.Kind);
        Assert.Equal(2, AllRows(ambiguous).Count(row => row.Kind == PaletteRowKind.RestoreSet));
        AssertPrivate(ambiguous);

        var unknown = AnswerWithSuggestionsAndWebEnabled(space, shownId, [], "Bring back everything I was working on for Zephyr");
        Assert.Equal(PaletteCardKind.LocalNote, FirstRow(unknown).Card?.Kind);
        Assert.Contains("Zephyr", FirstRow(unknown).Title, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain(AllRows(unknown), row => row.Kind == PaletteRowKind.RestoreSet);
        AssertPrivate(unknown);
    }

    #endregion

    #region Actions - Request 4: Comparison candidates

    [Theory]
    [InlineData("Show me the three alternatives I was comparing last week")]
    [InlineData("the 3 options I compared last week")]
    [InlineData("show me the alternatives I was evaluating last week")]
    public void Request4FindsThreeComparedAlternativesFromLastWeek(string query) {
        var shownId = Guid.NewGuid();
        var lastWeek = Now.AddDays(-6);
        var space = BuildSpace(
            name: "Product",
            tabs: [TabJson(shownId, "Roadmap", "https://work.example/roadmap", "current", Now)],
            history: [
                HistoryJson("https://www.google.com/search?q=issue+tracker+pricing", "issue tracker pricing - Google Search", lastWeek.AddMinutes(-5)),
                HistoryJson("https://linear.app/pricing", "Linear Issue Tracker — Pricing", lastWeek),
                HistoryJson("https://www.atlassian.com/software/jira/pricing", "Jira Issue Tracker — Pricing", lastWeek.AddMinutes(4)),
                HistoryJson("https://shortcut.com/pricing", "Shortcut Issue Tracker — Pricing", lastWeek.AddMinutes(9)),
                HistoryJson("https://todaynews.example/story", "Daily Headlines", Now.AddHours(-1)),
                HistoryJson("https://ancient.example/pricing", "Old Pricing Page", Now.AddDays(-25)),
            ]);

        var answer = AnswerWithSuggestionsAndWebEnabled(space, shownId, [], query);
        var lead = Confirmable(answer, PaletteRowKind.RestoreSet);
        var rows = AllRows(answer);

        Assert.Equal(PaletteRowKind.RestoreSet, lead.Kind);
        Assert.Equal(3, lead.BatchAction!.Addresses.Count);
        Assert.Contains(rows, row => row.Address == "https://linear.app/pricing");
        Assert.Contains(rows, row => row.Address == "https://www.atlassian.com/software/jira/pricing");
        Assert.Contains(rows, row => row.Address == "https://shortcut.com/pricing");
        Assert.DoesNotContain(rows, row => row.Kind != PaletteRowKind.Search && row.Address?.Contains("google.com/search") == true);
        Assert.DoesNotContain(rows, row => row.Address?.Contains("todaynews.example") == true);
        Assert.DoesNotContain(rows, row => row.Address?.Contains("ancient.example") == true);
        AssertPrivate(answer);
    }

    [Fact]
    public void Request4NeverInventsAThirdAlternativeAndAsksOnAmbiguity() {
        var shownId = Guid.NewGuid();
        var lastWeek = Now.AddDays(-6);
        var onlyTwoSpace = BuildSpace(
            name: "Product",
            tabs: [TabJson(shownId, "Home", "https://work.example", "current", Now)],
            history: [
                HistoryJson("https://plausible.io/pricing", "Plausible Analytics Pricing", lastWeek),
                HistoryJson("https://usefathom.com/pricing", "Fathom Analytics Pricing", lastWeek.AddMinutes(5)),
            ]);

        var twoAnswer = AnswerWithSuggestionsAndWebEnabled(onlyTwoSpace, shownId, [], "Show me the three alternatives I was comparing last week");
        var twoLead = Confirmable(twoAnswer, PaletteRowKind.RestoreSet);
        Assert.Equal(PaletteRowKind.RestoreSet, twoLead.Kind);
        Assert.Equal(2, twoLead.BatchAction!.Addresses.Count);
        Assert.Contains("Found 2 of 3", FirstRow(twoAnswer).Title, StringComparison.OrdinalIgnoreCase);

        // Two equally strong clusters last week -> asks for explicit choice.
        var earlierLastWeek = Now.AddDays(-9);
        var ambiguousSpace = BuildSpace(
            name: "Product",
            tabs: [TabJson(shownId, "Home", "https://work.example", "current", Now)],
            history: [
                HistoryJson("https://plausible.io/pricing", "Plausible Analytics Pricing", lastWeek),
                HistoryJson("https://usefathom.com/pricing", "Fathom Analytics Pricing", lastWeek.AddMinutes(4)),
                HistoryJson("https://posthog.com/pricing", "PostHog Analytics Pricing", lastWeek.AddMinutes(8)),
                HistoryJson("https://obsidian.md/pricing", "Obsidian Notes Pricing", earlierLastWeek),
                HistoryJson("https://notion.so/pricing", "Notion Notes Pricing", earlierLastWeek.AddMinutes(4)),
                HistoryJson("https://craft.do/pricing", "Craft Notes Pricing", earlierLastWeek.AddMinutes(8)),
            ]);

        var ambiguousAnswer = AnswerWithSuggestionsAndWebEnabled(ambiguousSpace, shownId, [], "Show me the three alternatives I was comparing last week");
        Assert.Equal(PaletteCardKind.LocalNote, FirstRow(ambiguousAnswer).Card?.Kind);
        Assert.Contains("2 comparison sessions", FirstRow(ambiguousAnswer).Title, StringComparison.OrdinalIgnoreCase);
        Assert.Equal(2, AllRows(ambiguousAnswer).Count(row => row.Kind == PaletteRowKind.RestoreSet));
        AssertPrivate(ambiguousAnswer);
    }

    #endregion

    #region Actions - Request 5: Explicit Space / identity switching & locks

    [Theory]
    [InlineData("Open this site with my work identity")]
    [InlineData("open this page in my work space")]
    [InlineData("reopen current site using work profile")]
    [InlineData("use my work identity for this site")]
    public void Request5OffersExplicitSpaceChoiceAndOpensWithoutLosingCurrentTab(string query) {
        var personalId = Guid.NewGuid();
        var workId = Guid.NewGuid();
        var shownTabId = Guid.NewGuid();
        var session = SessionJson(
            BuildSpaceJson(personalId, "Personal", tabs: [TabJson(shownTabId, "Stripe Docs", "https://docs.stripe.com/api", "current", Now)]),
            BuildSpaceJson(workId, "Work", tabs: [TabJson(Guid.NewGuid(), "Work Secret Tab", "https://internal.work.example/secret", "current", Now)]));
        session["spaces"]![0]!["browsingPreferences"]!["searchSuggestionsEnabled"] = true;

        using var device = new LocalTestApp(session);
        var window = device.Open(personalId, shownTabId);
        var answer = device.Query(new PaletteSuggestions(window, query, [], [], [], Provider: null, Scope: null,
            AllowsCompletion: true, Pasteboard: null));

        AssertPrivate(answer);
        var lead = Confirmable(answer, PaletteRowKind.OpenInSpace);
        Assert.Equal(workId, lead.SubjectId);
        Assert.Equal("https://docs.stripe.com/", lead.Address);
        Assert.Contains("Separate Space profile", lead.Subtitle, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("signed in", lead.Subtitle, StringComparison.OrdinalIgnoreCase);
        // Never leaks target Space tabs.
        Assert.DoesNotContain(AllRows(answer), row => row.Title.Contains("Work Secret", StringComparison.OrdinalIgnoreCase));
        // Never mutates on type.
        Assert.Single(device.Session.Spaces[1].Tabs);

        // Explicit activation via OpenAddress opens in Work and keeps Personal tab intact.
        var newWorkTabId = Guid.NewGuid();
        device.Send(new OpenAddress(device.WorkspaceId, window, workId, newWorkTabId, lead.Address!));
        Assert.Single(device.Session.Spaces[0].Tabs);
        Assert.Equal(2, device.Session.Spaces[1].Tabs.Count);
        Assert.Contains(device.Session.Spaces[1].Tabs, tab => tab.Id == newWorkTabId && tab.Url == "https://docs.stripe.com/");
    }

    [Fact]
    public void Request5RespectsLockedSpacesAmbiguitySubSpaceProfileAndPrivateWindows() {
        var personalId = Guid.NewGuid();
        var lockedWorkId = Guid.NewGuid();
        var shownTabId = Guid.NewGuid();
        var personal = BuildSpace("Personal", [TabJson(shownTabId, "Docs", "https://docs.example/guide", "current", Now)]);
        var lockedWork = BuildSpace("Work", [TabJson(Guid.NewGuid(), "Locked Payroll", "https://payroll.example", "current", Now)],
            id: lockedWorkId);

        // Locked target Space: refuses direct open and never exposes locked tabs.
        var lockedAnswer = AnswerWithSuggestionsAndWebEnabled(personal, shownTabId, [lockedWork],
            "Open this site with my work identity", lockedSpaces: new HashSet<Guid> { lockedWorkId });
        Assert.Equal(PaletteCardKind.LocalNote, FirstRow(lockedAnswer).Card?.Kind);
        Assert.Contains("locked", FirstRow(lockedAnswer).Title, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain(AllRows(lockedAnswer), row => row.Kind == PaletteRowKind.OpenInSpace);
        Assert.DoesNotContain(AllRows(lockedAnswer), row => row.Title.Contains("Payroll", StringComparison.OrdinalIgnoreCase));
        var unlockRow = Assert.Single(AllRows(lockedAnswer), row => row.Kind == PaletteRowKind.Space);
        Assert.Equal(lockedWorkId, unlockRow.SubjectId);
        Assert.Null(unlockRow.Address);

        // Multiple matching Spaces -> explicit choice, no silent switch.
        var workA = BuildSpace("Work", []);
        var workB = BuildSpace("Work Ops", []);
        var ambiguous = AnswerWithSuggestionsAndWebEnabled(personal, shownTabId, [workA, workB], "Open this site with another identity");
        Assert.Equal(PaletteCardKind.LocalNote, FirstRow(ambiguous).Card?.Kind);
        Assert.Equal(2, AllRows(ambiguous).Count(row => row.Kind == PaletteRowKind.OpenInSpace));

        // Private window -> isolated, never switches Spaces.
        var privatePalette = new Palette(personal, shownTabId, isPrivate: true, allowsInternalPages: true, AppPreferences.Default,
            SearchCatalog.Starting(null, null), PaletteMemory.Starting(Now), [workA], Now, Eastern);
        var privateAnswer = privatePalette.Answer(new PaletteSuggestions(Guid.NewGuid(), "Open this site with my work identity",
            [], [], [], null, null, true, null));
        Assert.Equal(PaletteCardKind.LocalNote, FirstRow(privateAnswer).Card?.Kind);
        Assert.Contains("Private", FirstRow(privateAnswer).Title, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain(AllRows(privateAnswer), row => row.Kind == PaletteRowKind.OpenInSpace);
        AssertPrivate(privateAnswer);
    }

    #endregion

    #region Actions - Request 6: Previewed, reversible organization

    [Theory]
    [InlineData("Put away everything unrelated to my current project")]
    [InlineData("archive tabs unrelated to this project")]
    [InlineData("stash unrelated tabs")]
    [InlineData("put away everything unrelated to Turner")]
    public void Request6PreviewsAndReversiblyArchivesOnlyUnrelatedOpenTabs(string query) {
        var spaceId = Guid.NewGuid();
        var shownTurnerId = Guid.NewGuid();
        var relatedTurnerId = Guid.NewGuid();
        var pinnedUnrelatedId = Guid.NewGuid();
        var savedUnrelatedId = Guid.NewGuid();
        var unrelatedOpen1 = Guid.NewGuid();
        var unrelatedOpen2 = Guid.NewGuid();
        var folderId = Guid.NewGuid();

        var session = SessionJson(BuildSpaceJson(
            id: spaceId,
            name: "Work",
            tabs: [
                TabJson(pinnedUnrelatedId, "Calendar", "https://calendar.example/week", "pinned", Now.AddHours(-5)),
                TabJson(savedUnrelatedId, "Handbook", "https://wiki.example/handbook", "saved", Now.AddHours(-4)),
                TabJson(shownTurnerId, "Turner API Docs", "https://docs.turner.example/api", "current", Now),
                TabJson(relatedTurnerId, "Turner Issue #42", "https://github.com/turner/web/issues/42", "current", Now.AddMinutes(-10)),
                TabJson(unrelatedOpen1, "Lofi Beats", "https://youtube.com/watch?v=abc", "current", Now.AddHours(-1)),
                TabJson(unrelatedOpen2, "Flight Deals", "https://flights.example/deals", "current", Now.AddHours(-2)),
            ],
            folders: [new JsonObject {
                ["id"] = new JsonObject { ["rawValue"] = folderId.ToString("D") },
                ["title"] = "Turner",
                ["location"] = "saved",
            }]));
        session["spaces"]![0]!["browsingPreferences"]!["searchSuggestionsEnabled"] = true;

        using var device = new LocalTestApp(session);
        var window = device.Open(spaceId, shownTurnerId);
        var answer = device.Query(new PaletteSuggestions(window, query, [], [], [], null, null, true, null));

        AssertPrivate(answer);
        var lead = Confirmable(answer, PaletteRowKind.ArchiveSet);
        Assert.NotNull(lead.BatchAction);
        Assert.Equal(new HashSet<Guid> { unrelatedOpen1, unrelatedOpen2 }, lead.BatchAction!.TabIds.ToHashSet());
        // Durable tabs & project tabs are NEVER targeted.
        Assert.DoesNotContain(pinnedUnrelatedId, lead.BatchAction.TabIds);
        Assert.DoesNotContain(savedUnrelatedId, lead.BatchAction.TabIds);
        Assert.DoesNotContain(shownTurnerId, lead.BatchAction.TabIds);
        Assert.DoesNotContain(relatedTurnerId, lead.BatchAction.TabIds);

        // Preview section shows the exact unrelated tabs.
        var previewGroup = Assert.Single(answer.Groups, group => group.Section == PaletteSection.Preview);
        Assert.Equal(2, previewGroup.Rows.Count);

        // Typing did NOT mutate session state.
        Assert.Equal(6, device.Session.Spaces[0].Tabs.Count);

        var order = device.Session.Spaces[0].Tabs.Select(tab => tab.Id).ToArray();
        // Explicit activation archives ONLY the 2 unrelated open tabs.
        device.Send(new ArchiveTabs(device.WorkspaceId, window, spaceId, lead.BatchAction.TabIds));
        var afterArchive = device.Session.Spaces[0];
        Assert.Equal(4, afterArchive.Tabs.Count);
        Assert.Contains(afterArchive.Tabs, tab => tab.Id == pinnedUnrelatedId);
        Assert.Contains(afterArchive.Tabs, tab => tab.Id == savedUnrelatedId);
        Assert.Contains(afterArchive.Tabs, tab => tab.Id == shownTurnerId);
        Assert.Contains(afterArchive.Tabs, tab => tab.Id == relatedTurnerId);
        Assert.Equal(2, afterArchive.ArchivedTabs.Count);

        // Send the same intent as the Mac Undo notice.
        device.Send(new RestoreTabSet(device.WorkspaceId, window, spaceId, lead.BatchAction.TabIds, [], [], order));
        var afterUndo = device.Session.Spaces[0];
        Assert.Equal(order, afterUndo.Tabs.Select(tab => tab.Id));
        Assert.Contains(afterUndo.Tabs, tab => tab.Id == unrelatedOpen1);
        Assert.Contains(afterUndo.Tabs, tab => tab.Id == unrelatedOpen2);
    }

    [Fact]
    public void Request6NeverClosesTabsOnGuessesWhenCurrentProjectIsAmbiguous() {
        var startPageId = Guid.NewGuid();
        var tabA = Guid.NewGuid();
        var tabB = Guid.NewGuid();
        var space = BuildSpace(
            name: "Work",
            tabs: [
                TabJson(startPageId, "Start Page", null, "current", Now),
                TabJson(tabA, "Random News", "https://news.example/front", "current", Now.AddMinutes(-10)),
                TabJson(tabB, "Weather Report", "https://weather.example/nyc", "current", Now.AddMinutes(-20)),
            ]);

        var answer = AnswerWithSuggestionsAndWebEnabled(space, startPageId, [], "Put away everything unrelated to my current project");
        var first = FirstRow(answer);

        Assert.Equal(PaletteCardKind.LocalNote, first.Card?.Kind);
        Assert.DoesNotContain(AllRows(answer), row => row.Kind == PaletteRowKind.ArchiveSet);
        AssertPrivate(answer);
    }

    [Fact]
    public void CoreIntentsEnforceDurableTabAndLockedSpaceAuthorization() {
        var spaceId = Guid.NewGuid();
        var lockedId = Guid.NewGuid();
        var pinnedId = Guid.NewGuid();
        var openId = Guid.NewGuid();
        var session = SessionJson(
            BuildSpaceJson(spaceId, "Personal", tabs: [
                TabJson(pinnedId, "Pinned", "https://pinned.example", "pinned", Now),
                TabJson(openId, "Open", "https://open.example", "current", Now),
            ]),
            BuildSpaceJson(lockedId, "Vault", tabs: [TabJson(Guid.NewGuid(), "Vault Tab", "https://vault.example", "current", Now)],
                accessPolicy: "requireBiometrics"));

        using var device = new LocalTestApp(session);
        var window = device.Open(spaceId, openId);

        // ArchiveTabs rejects durable pinned tab with CurrentTabsOnly.
        var durableRefusal = Assert.Throws<Rejected>(() => { device.Send(new ArchiveTabs(device.WorkspaceId, window, spaceId, [pinnedId])); });
        Assert.IsType<CurrentTabsOnly>(durableRefusal.Rejection);

        // OpenAddress, ArchiveTabs, and RestoreTabSet reject locked Space with SpaceLocked.
        var openLocked = Assert.Throws<Rejected>(() => { device.Send(new OpenAddress(device.WorkspaceId, window, lockedId, Guid.NewGuid(), "https://docs.example")); });
        Assert.IsType<SpaceLocked>(openLocked.Rejection);
        var archiveLocked = Assert.Throws<Rejected>(() => { device.Send(new ArchiveTabs(device.WorkspaceId, window, lockedId, [Guid.NewGuid()])); });
        Assert.IsType<SpaceLocked>(archiveLocked.Rejection);
        var restoreLocked = Assert.Throws<Rejected>(() => { device.Send(new RestoreTabSet(device.WorkspaceId, window, lockedId, [], ["https://docs.example"], [Guid.NewGuid()], [])); });
        Assert.IsType<SpaceLocked>(restoreLocked.Rejection);
    }

    #endregion

    #region Actions - Negative privacy, ordinary navigation, and large-history latency

    [Theory]
    [InlineData("Hide other tabs for a while")]
    [InlineData("Hide the other tabs until the Quartz review")]
    public void HideOtherTabsStaysLocalWithoutArchivingAnything(string query) {
        var shownId = Guid.NewGuid();
        var space = BuildSpace("Work", [TabJson(shownId, "Quartz", "https://example.com", "current", Now)]);
        for (int length = 1; length <= query.Length; length++) {
            var partial = AnswerWithSuggestionsAndWebEnabled(space, shownId, [], query[..length]);
            Assert.Null(partial.SuggestionAddress);
            Assert.Null(partial.WebLookup);
            Assert.DoesNotContain(AllRows(partial), row => row.BatchAction is not null);
        }
        var answer = AnswerWithSuggestionsAndWebEnabled(space, shownId, [], query);
        AssertPrivate(answer);
        Assert.Equal(PaletteCardKind.LocalNote, FirstRow(answer).Card?.Kind);
    }

    [Theory]
    [InlineData("github.com/settings")]
    [InlineData("kitchen tiles")]
    [InlineData("hide other toolbars")]
    [InlineData("24 * 7")]
    [InlineData("define ephemeral")]
    [InlineData("how do i split view")]
    public void OrdinaryNavigationAndSearchesStayUnchanged(string query) {
        var shownId = Guid.NewGuid();
        var space = BuildSpace("Personal", [TabJson(shownId, "Home", "https://example.com", "current", Now)]);
        var answer = AnswerWithSuggestionsAndWebEnabled(space, shownId, [], query);

        Assert.False(answer.KeepsQueryPrivate);
        Assert.DoesNotContain(AllRows(answer), row => row.Kind is var kind && (kind == PaletteRowKind.OpenInSpace
            || kind == PaletteRowKind.RestoreSet || kind == PaletteRowKind.ArchiveSet));
        if (query == "kitchen tiles") Assert.NotNull(answer.SuggestionAddress);
    }

    [Fact]
    public void LockedCurrentSpaceAndOtherSpacesNeverLeakDataAcrossAllSixRequests() {
        var otherSpace = BuildSpace("Secret Work",
            tabs: [TabJson(Guid.NewGuid(), "How Humans Learn with AI", "https://arxiv.org/pdf/2604.01822", "current", Now.AddHours(-1))],
            history: [
                HistoryJson("https://docs.swift.org/concurrency/", "Swift Concurrency Docs", new DateTimeOffset(2026, 12, 18, 16, 15, 0, TimeSpan.Zero)),
                HistoryJson("https://turner.example/secret", "Turner Confidential", Now.AddHours(-1)),
                HistoryJson("https://linear.app/pricing", "Linear Pricing", Now.AddDays(-6)),
                HistoryJson("https://shortcut.com/pricing", "Shortcut Pricing", Now.AddDays(-6).AddMinutes(4)),
                HistoryJson("https://atlassian.com/jira/pricing", "Jira Pricing", Now.AddDays(-6).AddMinutes(8)),
            ]);
        var emptyCurrent = BuildSpace("Personal", [TabJson(Guid.NewGuid(), "Blank", "https://example.com", "current", Now)]);
        string[] prompts = [
            "That paper about human learning with AI",
            "The documentation I was reading before lunch",
            "Bring back everything I was working on for Turner",
            "Show me the three alternatives I was comparing last week",
            "Open this site with my work identity",
            "Put away everything unrelated to my current project",
        ];

        // 1. Locked current Space (space: null) leaks zero data and stays private.
        var lockedPalette = new Palette(space: null, shownTabId: null, isPrivate: false, allowsInternalPages: true,
            AppPreferences.Default, SearchCatalog.Starting(null, null), PaletteMemory.Starting(Now), [otherSpace], Now, Eastern);
        foreach (var prompt in prompts) {
            var answer = lockedPalette.Answer(new PaletteSuggestions(Guid.NewGuid(), prompt, [], [], [], null, null, true, null));
            AssertPrivate(answer);
            Assert.Equal(PaletteCardKind.LocalNote, FirstRow(answer).Card?.Kind);
            Assert.DoesNotContain(AllRows(answer), row => row.Title.Contains("Turner", StringComparison.OrdinalIgnoreCase)
                || row.Title.Contains("Humans Learn", StringComparison.OrdinalIgnoreCase)
                || row.Title.Contains("Linear", StringComparison.OrdinalIgnoreCase));
        }

        // 2. Unlocked empty current Space never leaks otherSpace's tabs or history into Requests 1-4 or 6.
        foreach (var prompt in prompts.Where(item => !item.Contains("identity", StringComparison.OrdinalIgnoreCase))) {
            var answer = AnswerWithSuggestionsAndWebEnabled(emptyCurrent, emptyCurrent.Tabs[0].Id, [otherSpace], prompt);
            AssertPrivate(answer);
            Assert.DoesNotContain(AllRows(answer), row => row.Title.Contains("Confidential", StringComparison.OrdinalIgnoreCase)
                || row.Title.Contains("Humans Learn", StringComparison.OrdinalIgnoreCase)
                || row.Title.Contains("Swift Concurrency", StringComparison.OrdinalIgnoreCase)
                || row.Title.Contains("Linear", StringComparison.OrdinalIgnoreCase));
        }
    }

    [Fact]
    public void Request5TruthfullyReportsSharedSubSpaceProfileWithoutInferringSignIns() {
        var primaryId = Guid.NewGuid();
        var subId = Guid.NewGuid();
        var sharedProfile = Guid.NewGuid();
        var shownTabId = Guid.NewGuid();
        var primary = new SpaceState(primaryId, sharedProfile,
            new SpaceSettings("Personal", "circle", SpaceAccent.Indigo, null, StoredSessionCodec.DefaultBrowsingPreferences,
                StoredSessionCodec.DefaultCredentialPreferences, SpaceAccessPolicy.Open, true, null),
            [], [new TabState(shownTabId, "Docs", "https://docs.example/page", null, null, "globe", null, null, null,
                TabPlacement.Current, null, null, Now, null, null, null, false)], [], [], []);
        var subSpace = new SpaceState(subId, Guid.NewGuid(),
            new SpaceSettings("Work", "briefcase", SpaceAccent.Indigo, null, StoredSessionCodec.DefaultBrowsingPreferences,
                StoredSessionCodec.DefaultCredentialPreferences, SpaceAccessPolicy.Open, true, null),
            [], [], [], [], [], Membership: new SpaceMembership(primaryId, sharedProfile, Now));

        var answer = AnswerWithSuggestionsAndWebEnabled(primary, shownTabId, [subSpace], "Open this site with my work identity");
        var lead = Confirmable(answer, PaletteRowKind.OpenInSpace);
        Assert.Contains("Shares profile with Personal", lead.Subtitle, StringComparison.OrdinalIgnoreCase);
        AssertPrivate(answer);
    }

    [Fact]
    public void Request6ProtectsSplitPartnerTabsEvenWhenTheirTitleDiffers() {
        var shownId = Guid.NewGuid();
        var splitPartnerId = Guid.NewGuid();
        var unrelatedId = Guid.NewGuid();
        var splitGroupId = Guid.NewGuid();
        var shownTab = TabJson(shownId, "Turner API Docs", "https://docs.turner.example/api", "current", Now);
        shownTab["splitGroupID"] = new JsonObject { ["rawValue"] = splitGroupId.ToString("D") };
        var partnerTab = TabJson(splitPartnerId, "Scratchpad Calculator", "https://calc.example/scratch", "current", Now);
        partnerTab["splitGroupID"] = new JsonObject { ["rawValue"] = splitGroupId.ToString("D") };
        var space = BuildSpace("Work", [
            shownTab,
            partnerTab,
            TabJson(unrelatedId, "Sports Scores", "https://sports.example/scores", "current", Now.AddHours(-1)),
        ]);

        var answer = AnswerWithSuggestionsAndWebEnabled(space, shownId, [], "Put away everything unrelated to my current project");
        var lead = Confirmable(answer, PaletteRowKind.ArchiveSet);
        Assert.Equal([unrelatedId], lead.BatchAction!.TabIds);
        Assert.DoesNotContain(splitPartnerId, lead.BatchAction.TabIds);
    }

    [Fact]
    public void OnlyPreviewedTabsCanBeArchivedEvenInALargeSpace() {
        var current = Guid.NewGuid();
        List<JsonNode> tabs = [TabJson(current, "Quartz notes", "https://quartz.example", "current", Now)];
        for (int index = 0; index < 13; index++)
            tabs.Add(TabJson(Guid.NewGuid(), $"Grocery {index}", $"https://shop.example/{index}", "current", Now));
        var answer = AnswerWithSuggestionsAndWebEnabled(BuildSpace("Lab", tabs), current, [],
            "Put away everything unrelated to my current project");
        var action = Confirmable(answer, PaletteRowKind.ArchiveSet);
        var preview = Assert.Single(answer.Groups, group => group.Section == PaletteSection.Preview);
        Assert.Equal(PaletteSection.Preview.Limit, preview.Rows.Count);
        Assert.Equal(preview.Rows.Select(row => row.TabId!.Value), action.BatchAction!.TabIds);
        AssertPrivate(answer);
    }

    [Fact]
    public void DisabledArchiveAndScopeSuggestionsNeverRevealClosedTabsOrSendExplicitLocalQueries() {
        var current = Guid.NewGuid();
        var space = BuildSpace("Lab", [TabJson(current, "Start", null, "current", Now)],
            archivedTabs: [ArchivedJson(Guid.NewGuid(), "Quartz budget", "https://quartz.example/budget", Now)]);
        var defaults = AppPreferences.Default;
        var app = defaults with {
            Palette = defaults.Palette with {
                Sources = [.. defaults.Palette.Sources.Select(choice =>
                    choice.Source == PaletteSource.Scopes || choice.Source == PaletteSource.ArchivedTabs
                        ? choice with { IsEnabled = false } : choice)],
            },
        };
        var palette = new Palette(space, current, false, true, app, SearchCatalog.Starting(null, null),
            PaletteMemory.Starting(Now), [], Now, Eastern);
        foreach (var text in new[] { "Bring back everything I was working on for Quartz",
            "Bring back everything I was working on", "@local Quartz budget" }) {
            var answer = palette.Answer(new PaletteSuggestions(Guid.NewGuid(), text, [], [], ["stale"], null, null, true, null));
            AssertPrivate(answer);
            Assert.DoesNotContain(AllRows(answer), row => row.BatchAction is not null
                || row.Kind == PaletteRowKind.ArchivedTab || row.Kind == PaletteRowKind.SearchSuggestion);
        }
    }

    [Fact]
    public void LargeHistoryLatencyStaysFastForOrdinaryAndNaturalQueries() {
        var shownId = Guid.NewGuid();
        var paperTime = Now.AddHours(-2);
        var beforeLunch = new DateTimeOffset(2026, 12, 18, 16, 15, 0, TimeSpan.Zero);
        var lastWeek = Now.AddDays(-6);
        List<JsonNode> history = [
            HistoryJson("https://arxiv.org/pdf/2604.01822", "How Humans Learn with AI Systems", paperTime),
            HistoryJson("https://docs.swift.org/swift-book/concurrency/", "Concurrency — Swift Documentation", beforeLunch),
            HistoryJson("https://linear.app/pricing", "Linear Issue Tracker Pricing", lastWeek),
            HistoryJson("https://www.atlassian.com/software/jira/pricing", "Jira Issue Tracker Pricing", lastWeek.AddMinutes(4)),
            HistoryJson("https://shortcut.com/pricing", "Shortcut Issue Tracker Pricing", lastWeek.AddMinutes(8)),
            HistoryJson("https://turner.example/spec", "Turner Architecture Spec", Now.AddHours(-3)),
        ];
        for (int index = 0; index < 5_000; index++) {
            history.Add(HistoryJson($"https://site{index % 200}.example/page-{index}", $"Sample Entry {index}",
                Now.AddMinutes(-(index * 7 + 90))));
        }
        var space = BuildSpace("Studio", [
            TabJson(shownId, "Turner API Docs", "https://docs.turner.example/api", "current", Now),
            TabJson(Guid.NewGuid(), "Unrelated Video", "https://youtube.com/watch?v=123", "current", Now.AddHours(-1)),
        ], history: history);
        var work = BuildSpace("Work", []);

        string[] naturalQueries = [
            "That paper about human learning with AI",
            "The documentation I was reading before lunch",
            "Bring back everything I was working on for Turner",
            "Show me the three alternatives I was comparing last week",
            "Open this site with my work identity",
            "Put away everything unrelated to my current project",
        ];
        string[] ordinaryQueries = ["site42", "turner", "sample entry", "arxiv", "docs", "pricing"];

        var palette = new Palette(space, shownId, isPrivate: false, allowsInternalPages: true, AppPreferences.Default,
            SearchCatalog.Starting(null, null), PaletteMemory.Starting(Now.AddDays(1)), [work], Now, Eastern);

        double MeasureMedian(string[] queries) {
            foreach (var q in queries)
                palette.Answer(new PaletteSuggestions(Guid.NewGuid(), q, [], [], [], null, null, true, null));
            List<double> samples = [];
            for (int round = 0; round < 7; round++) {
                foreach (var q in queries) {
                    long start = Stopwatch.GetTimestamp();
                    palette.Answer(new PaletteSuggestions(Guid.NewGuid(), q, [], [], [], null, null, true, null));
                    samples.Add(Stopwatch.GetElapsedTime(start).TotalMilliseconds);
                }
            }
            samples.Sort();
            return samples[samples.Count / 2];
        }

        double ordinaryMedian = MeasureMedian(ordinaryQueries);
        double naturalMedian = MeasureMedian(naturalQueries);
        output.WriteLine($"5,006 history entries — ordinary median: {ordinaryMedian:F2} ms, natural median: {naturalMedian:F2} ms");
        Assert.True(ordinaryMedian <= 12, $"Ordinary median {ordinaryMedian:F2} ms exceeded budget");
        Assert.True(naturalMedian <= 15, $"Natural median {naturalMedian:F2} ms exceeded budget");
    }

    #endregion

    #region Actions - Helpers

    private static PaletteAnswer AnswerWithSuggestionsAndWebEnabled(SpaceState space, Guid? shownTabId,
        IReadOnlyList<SpaceState> others, string text, IReadOnlySet<Guid>? lockedSpaces = null) {
        var prefs = AppPreferences.Default with {
            Palette = AppPreferences.Default.Palette with {
                Sources = [.. AppPreferences.Default.Palette.Sources.Select(choice =>
                    choice.Source == PaletteSource.WebAnswers || choice.Source == PaletteSource.ArchivedTabs ? choice with { IsEnabled = true } : choice)],
            },
        };
        var suggesting = space with {
            Settings = space.Settings with {
                BrowsingPreferences = space.Settings.BrowsingPreferences with {
                    FollowsDefaultSuggestions = false,
                    SearchSuggestionsEnabled = true,
                },
            },
        };
        var palette = new Palette(suggesting, shownTabId, isPrivate: false, allowsInternalPages: true, prefs,
            SearchCatalog.Starting(null, null), PaletteMemory.Starting(Now.AddDays(1)), others, Now, Eastern,
            lockedSpaces: lockedSpaces);
        return palette.Answer(new PaletteSuggestions(Guid.NewGuid(), text, [], [], [], Provider: null, Scope: null,
            AllowsCompletion: true, Pasteboard: null));
    }

    private static void AssertPrivate(PaletteAnswer answer) {
        Assert.True(answer.KeepsQueryPrivate);
        Assert.Null(answer.SuggestionAddress);
        Assert.Null(answer.WebLookup);
        Assert.DoesNotContain(AllRows(answer), row => row.Kind == PaletteRowKind.Search);
    }

    private static PaletteRow Confirmable(PaletteAnswer answer, PaletteRowKind kind) {
        Assert.Equal(PaletteCardKind.LocalNote, FirstRow(answer).Card?.Kind);
        Assert.Null(FirstRow(answer).BatchAction);
        return Assert.Single(AllRows(answer), row => row.Kind == kind);
    }

    private static PaletteRow FirstRow(PaletteAnswer answer) => answer.Groups[0].Rows[0];

    private static List<PaletteRow> AllRows(PaletteAnswer answer) => [.. answer.Groups.SelectMany(group => group.Rows)];

    private static SpaceState BuildSpace(string name, IReadOnlyList<JsonNode> tabs, IReadOnlyList<JsonNode>? history = null,
        IReadOnlyList<JsonNode>? archivedTabs = null, IReadOnlyList<JsonNode>? folders = null, Guid? id = null) =>
        StoredSessionCodec.DecodeSpace(BuildSpaceJson(id ?? Guid.NewGuid(), name, tabs, history, archivedTabs, folders));

    private static JsonObject SessionJson(params JsonObject[] spaces) => new() {
        ["version"] = 2,
        ["spaces"] = new JsonArray([.. spaces]),
    };

    private static JsonObject BuildSpaceJson(Guid id, string name, IReadOnlyList<JsonNode> tabs,
        IReadOnlyList<JsonNode>? history = null, IReadOnlyList<JsonNode>? archivedTabs = null,
        IReadOnlyList<JsonNode>? folders = null, string? accessPolicy = null) {
        var space = new JsonObject {
            ["id"] = new JsonObject { ["rawValue"] = id.ToString("D") },
            ["profile"] = new JsonObject { ["id"] = Guid.NewGuid().ToString("D") },
            ["name"] = name,
            ["tabs"] = new JsonArray([.. tabs]),
            ["folders"] = new JsonArray([.. (folders ?? [])]),
            ["archivedTabs"] = new JsonArray([.. (archivedTabs ?? [])]),
            ["history"] = new JsonArray([.. (history ?? [])]),
            ["browsingPreferences"] = new JsonObject {
                ["followsDefaultSuggestions"] = false,
                ["searchSuggestionsEnabled"] = false,
            },
        };
        if (accessPolicy is not null) space["accessPolicy"] = accessPolicy;
        return space;
    }

    private static JsonObject TabJson(Guid id, string title, string? url, string placement, DateTimeOffset lastActivatedAt) {
        var tab = new JsonObject {
            ["id"] = new JsonObject { ["rawValue"] = id.ToString("D") },
            ["title"] = title,
            ["placement"] = placement,
            ["symbol"] = "globe",
            ["lastActivatedAt"] = StoredSessionCodec.Seconds(lastActivatedAt),
        };
        if (url is not null) {
            tab["url"] = url;
            if (placement is "pinned" or "saved") tab["savedURL"] = url;
        }
        return tab;
    }

    private static JsonObject ArchivedJson(Guid tabId, string title, string url, DateTimeOffset archivedAt) => new() {
        ["tab"] = TabJson(tabId, title, url, "current", archivedAt),
        ["archivedAt"] = StoredSessionCodec.Seconds(archivedAt),
        ["reason"] = "closed",
    };

    private static JsonObject HistoryJson(string url, string title, DateTimeOffset visitedAt, Guid? id = null) => new() {
        ["id"] = (id ?? Guid.NewGuid()).ToString("D"),
        ["url"] = url,
        ["title"] = title,
        ["firstVisitedAt"] = StoredSessionCodec.Seconds(visitedAt.AddMinutes(-5)),
        ["lastVisitedAt"] = StoredSessionCodec.Seconds(visitedAt),
        ["visitCount"] = 1,
    };

    #endregion

    #region Types

    private sealed class LocalTestApp : IDisposable {
        private readonly OdeApp app;

        public LocalTestApp(JsonNode session) {
            app = new(new AppConfiguration(null, DevicePlatform.Desktop), new TestClock(Now), new TestIds());
            WorkspaceId = TestWorkspaces.Open(app, session);
        }

        public Guid WorkspaceId { get; }
        public SessionState Session => app.Workspace(WorkspaceId).Current;

        public Guid Open(Guid spaceId, Guid? shownTabId) {
            var windowId = Guid.NewGuid();
            app.Send(new OpenWindow(windowId, WorkspaceId, Saved: false, CopyingWindowId: null, ShowingSpaceId: spaceId,
                [new ShownTab(spaceId, shownTabId)], RestoresTabs: true));
            return windowId;
        }

        public TAnswer Query<TAnswer>(Query<TAnswer> query) => app.Query(query);
        public IReadOnlyList<Change> Send(Intent intent) => app.Send(intent);
        public void Dispose() => app.Dispose();
    }

    #endregion
}
