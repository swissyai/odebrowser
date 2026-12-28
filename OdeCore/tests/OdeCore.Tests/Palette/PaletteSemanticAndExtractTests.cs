using System.Text.Json.Nodes;

using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// Focused behavioral and privacy contract tests for hybrid semantic `@local`
/// recall and one-keystroke `@extract` / Split View comparison synthesis.
public sealed class PaletteSemanticAndExtractTests {
    #region Static Variables

    private static readonly DateTimeOffset Now = new(2026, 12, 28, 14, 0, 0, TimeSpan.Zero);

    #endregion

    #region Actions - Hybrid Semantic @local Recall

    [Fact]
    public void LocalScopeFusesSemanticMatchesForSynonymQueriesAndKeepsQueryPrivate() {
        var shownTabId = Guid.NewGuid();
        var receiptTabId = Guid.NewGuid();
        var unrelatedTabId = Guid.NewGuid();
        var space = BuildSpace(
            name: "Work",
            tabs: [
                TabJson(shownTabId, "Start Page", null, "current", Now),
                TabJson(receiptTabId, "Receipt #4021 — Stripe", "https://dashboard.stripe.com/receipts/4021", "current", Now.AddHours(-1)),
                TabJson(unrelatedTabId, "Hiking Trails", "https://trails.example/yosemite", "current", Now.AddMinutes(-20)),
            ]);

        var palette = MakePalette(space, shownTabId);
        // Without semantic scores, lexical matching finds nothing for "payment invoice".
        var lexicalOnly = palette.Answer(MakeQuestion("payment invoice", scope: PaletteScope.Local));
        Assert.True(lexicalOnly.KeepsQueryPrivate);
        Assert.Null(lexicalOnly.SuggestionAddress);
        Assert.Null(lexicalOnly.WebLookup);
        Assert.DoesNotContain(AllRows(lexicalOnly), row => row.TabId == receiptTabId);

        // With local semantic scores, OdeCore ranks the Stripe receipt as a private local match.
        var hybrid = palette.Answer(MakeQuestion("payment invoice", scope: PaletteScope.Local,
            semanticMatches: [new(receiptTabId, "https://dashboard.stripe.com/receipts/4021", 0.86)]));
        Assert.True(hybrid.KeepsQueryPrivate);
        Assert.Null(hybrid.SuggestionAddress);
        Assert.Null(hybrid.WebLookup);
        var matched = Assert.Single(AllRows(hybrid), row => row.TabId == receiptTabId);
        Assert.Equal(PaletteRowKind.Tab, matched.Kind);
        Assert.Contains("Semantic match", matched.Subtitle, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void LocalScopeSemanticMatchesRespectLockedSpaceAndDisabledSources() {
        var shownTabId = Guid.NewGuid();
        var receiptTabId = Guid.NewGuid();
        var space = BuildSpace(
            name: "Finance",
            tabs: [
                TabJson(shownTabId, "Start Page", null, "current", Now),
                TabJson(receiptTabId, "Receipt #4021 — Stripe", "https://dashboard.stripe.com/receipts/4021", "current", Now.AddHours(-1)),
            ]);

        // Locked Space (space == null) must never expose semantic matches.
        var lockedPalette = MakePalette(space: null, shownTabId: null);
        var lockedAnswer = lockedPalette.Answer(MakeQuestion("payment invoice", scope: PaletteScope.Local,
            semanticMatches: [new(receiptTabId, "https://dashboard.stripe.com/receipts/4021", 0.95)]));
        Assert.True(lockedAnswer.KeepsQueryPrivate);
        Assert.DoesNotContain(AllRows(lockedAnswer), row => row.TabId == receiptTabId);

        // Disabled OpenTabs source must not surface an open tab even with a high semantic score.
        var prefs = AppPreferences.Default with {
            Palette = AppPreferences.Default.Palette with {
                Sources = [.. AppPreferences.Default.Palette.Sources.Select(choice =>
                    choice.Source == PaletteSource.OpenTabs ? choice with { IsEnabled = false } : choice)]
            }
        };
        var disabledPalette = MakePalette(space, shownTabId, preferences: prefs);
        var disabledAnswer = disabledPalette.Answer(MakeQuestion("payment invoice", scope: PaletteScope.Local,
            semanticMatches: [new(receiptTabId, "https://dashboard.stripe.com/receipts/4021", 0.95)]));
        Assert.True(disabledAnswer.KeepsQueryPrivate);
        Assert.DoesNotContain(AllRows(disabledAnswer), row => row.TabId == receiptTabId);
    }

    #endregion

    #region Actions - Private @extract Scope & Split View Comparison

    [Fact]
    public void ExtractScopeOffersStructuredFormatsWithoutSplitCompareWhenSinglePane() {
        var shownTabId = Guid.NewGuid();
        var space = BuildSpace(
            name: "Research",
            tabs: [TabJson(shownTabId, "Pricing — Acme", "https://acme.example/pricing", "current", Now)]);

        var answer = MakePalette(space, shownTabId).Answer(MakeQuestion("", scope: PaletteScope.Extract));
        var rows = AllRows(answer);

        Assert.True(answer.KeepsQueryPrivate);
        Assert.Null(answer.SuggestionAddress);
        Assert.Null(answer.WebLookup);
        Assert.Equal(4, rows.Count);
        Assert.All(rows, row => Assert.Equal(PaletteRowKind.ExtractPage, row.Kind));
        Assert.Contains(rows, row => row.ExtractFormat == PaletteExtractFormat.MarkdownTable);
        Assert.Contains(rows, row => row.ExtractFormat == PaletteExtractFormat.Json);
        Assert.Contains(rows, row => row.ExtractFormat == PaletteExtractFormat.Csv);
        Assert.Contains(rows, row => row.ExtractFormat == PaletteExtractFormat.Brief);
        Assert.DoesNotContain(rows, row => row.ExtractFormat == PaletteExtractFormat.CompareSplitPanes);
    }

    [Fact]
    public void ExtractScopeOffersCompareSplitViewPanesFirstWhenSplitViewIsActive() {
        var leftTabId = Guid.NewGuid();
        var rightTabId = Guid.NewGuid();
        var splitGroupId = Guid.NewGuid();
        var space = BuildSpace(
            name: "Research",
            tabs: [
                TabJson(leftTabId, "Plan A — Acme", "https://acme.example/a", "current", Now, splitGroupId),
                TabJson(rightTabId, "Plan B — Beta", "https://beta.example/b", "current", Now, splitGroupId),
            ]);

        var answer = MakePalette(space, leftTabId).Answer(MakeQuestion("", scope: PaletteScope.Extract));
        var rows = AllRows(answer);

        Assert.True(answer.KeepsQueryPrivate);
        Assert.Null(answer.SuggestionAddress);
        Assert.Equal(5, rows.Count);
        Assert.Equal(PaletteExtractFormat.CompareSplitPanes, rows[0].ExtractFormat);
        Assert.Contains("2 Split View panes", rows[0].Subtitle, StringComparison.Ordinal);
    }

    [Fact]
    public void ExtractNotationStaysPrivateEvenWhenScopeSuggestionsAreDisabled() {
        var shownTabId = Guid.NewGuid();
        var space = BuildSpace(
            name: "Work",
            tabs: [TabJson(shownTabId, "Docs", "https://docs.example/spec", "current", Now)]);
        var prefs = AppPreferences.Default with {
            Palette = AppPreferences.Default.Palette with {
                Sources = [.. AppPreferences.Default.Palette.Sources.Select(choice =>
                    choice.Source == PaletteSource.Scopes ? choice with { IsEnabled = false } : choice)]
            }
        };

        var answer = MakePalette(space, shownTabId, preferences: prefs).Answer(MakeQuestion("@extract json"));

        Assert.True(answer.KeepsQueryPrivate);
        Assert.Null(answer.SuggestionAddress);
        Assert.Null(answer.WebLookup);
        var first = Assert.Single(AllRows(answer));
        Assert.Equal(PaletteExtractFormat.Json, first.ExtractFormat);
    }

    #endregion

    #region Actions - Fixtures

    private static Palette MakePalette(SpaceState? space, Guid? shownTabId, AppPreferences? preferences = null) {
        var catalog = SearchCatalog.Starting(language: null, region: null);
        return new Palette(space, shownTabId, isPrivate: false, allowsInternalPages: true,
            preferences ?? AppPreferences.Default, catalog, PaletteMemory.Starting(Now), [], Now);
    }

    private static PaletteSuggestions MakeQuestion(string text, PaletteScope? scope = null,
        IReadOnlyList<PaletteSemanticMatch>? semanticMatches = null) =>
        new(Guid.NewGuid(), text, [], [], [], Provider: null, Scope: scope, AllowsCompletion: false, Pasteboard: null,
            SemanticMatches: semanticMatches);

    private static List<PaletteRow> AllRows(PaletteAnswer answer) => [.. answer.Groups.SelectMany(group => group.Rows)];

    private static SpaceState BuildSpace(string name, JsonArray tabs) =>
        StoredSessionCodec.DecodeSpace(new JsonObject {
            ["id"] = new JsonObject { ["rawValue"] = Guid.NewGuid().ToString("D") },
            ["profile"] = new JsonObject { ["id"] = Guid.NewGuid().ToString("D") },
            ["name"] = name,
            ["tabs"] = tabs,
            ["folders"] = new JsonArray(),
            ["history"] = new JsonArray(),
        });

    private static JsonObject TabJson(Guid id, string title, string? url, string placement, DateTimeOffset activatedAt,
        Guid? splitGroupId = null) {
        var obj = new JsonObject {
            ["id"] = new JsonObject { ["rawValue"] = id.ToString("D") },
            ["title"] = title,
            ["placement"] = placement,
            ["symbol"] = "globe",
            ["lastActivatedAt"] = StoredSessionCodec.Seconds(activatedAt),
        };
        if (url is not null) obj["url"] = url;
        if (splitGroupId is { } group) obj["splitGroupID"] = new JsonObject { ["rawValue"] = group.ToString("D") };
        return obj;
    }

    #endregion
}
