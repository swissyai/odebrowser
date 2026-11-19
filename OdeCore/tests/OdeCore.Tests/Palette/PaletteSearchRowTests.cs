using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// The search the person's default engine runs is marked, so the platform
/// shows only what was typed; a search anywhere else keeps the engine's name.
public sealed partial class BrowserContractsTests {
    private static readonly DateTimeOffset SearchedAt = new(2026, 11, 19, 9, 0, 0, TimeSpan.Zero);

    [Fact]
    public void OnlyTheSearchWithThePersonsDefaultEngineIsMarkedAsTheDefaults() {
        var catalog = SearchCatalog.Starting(language: null, region: null) with {
            DefaultBuiltIn = BuiltInSearchProvider.Google,
            PrivateBuiltIn = BuiltInSearchProvider.DuckDuckGo,
        };
        var stored = TestWorkspaces.Seed(SavedSession().Document["session"]!).Spaces[0];
        var follows = stored.Settings.BrowsingPreferences with { FollowsDefaultSearch = true };
        var space = stored with { Settings = stored.Settings with { BrowsingPreferences = follows } };
        PaletteRow Search(SpaceState searched, bool isPrivate, SearchProvider? entered = null) {
            var palette = new Palette(searched, shownTabId: null, isPrivate, allowsInternalPages: true, AppPreferences.Default, catalog,
                PaletteMemory.Starting(SearchedAt.AddDays(1)), [], SearchedAt);
            var answer = palette.Answer(new PaletteSuggestions(Guid.NewGuid(), "rain boots", [], [], [], entered, Scope: null,
                AllowsCompletion: true, Pasteboard: null));
            return answer.Groups.SelectMany(group => group.Rows).First(row => row.Kind == PaletteRowKind.Search);
        }

        var plain = Search(space, isPrivate: false);
        Assert.Equal(("Search Google", "rain boots", true), (plain.Title, plain.Subtitle, plain.SearchesDefault));

        // A private window searching with another engine names it.
        var privately = Search(space, isPrivate: true);
        Assert.Equal(("Search DuckDuckGo", false), (privately.Title, privately.SearchesDefault));

        // A Space that chose its own engine names it too.
        var preferences = space.Settings.BrowsingPreferences with {
            FollowsDefaultSearch = false,
            SelectedBuiltInEngine = BuiltInSearchProvider.Bing,
        };
        var chosen = space with { Settings = space.Settings with { BrowsingPreferences = preferences } };
        Assert.Equal(("Search Bing", false), (Search(chosen, isPrivate: false).Title, Search(chosen, isPrivate: false).SearchesDefault));

        // An engine entered by its keyword keeps its name.
        var entered = Search(space, isPrivate: false, catalog.Resolving(BuiltInSearchProvider.Bing));
        Assert.False(entered.SearchesDefault);

        // A private window whose engine is the default shows the plain search.
        var same = catalog with { PrivateBuiltIn = BuiltInSearchProvider.Google };
        var palette = new Palette(space, shownTabId: null, isPrivate: true, allowsInternalPages: true, AppPreferences.Default, same,
            PaletteMemory.Starting(SearchedAt.AddDays(1)), [], SearchedAt);
        Assert.True(palette.Answer(new PaletteSuggestions(Guid.NewGuid(), "rain boots", [], [], [], Provider: null, Scope: null,
            AllowsCompletion: true, Pasteboard: null)).Groups.SelectMany(group => group.Rows).First(row => row.Kind == PaletteRowKind.Search)
            .SearchesDefault);
    }
}
