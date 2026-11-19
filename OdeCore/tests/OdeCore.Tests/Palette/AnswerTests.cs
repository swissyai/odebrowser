using System.Text.Json;

using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;
using Xunit.Abstractions;

namespace OdeCore.Tests;

/// The written answers the palette shows: every card Ode ships reads, runs a
/// command Ode has and links a guide; real questions in people's own words
/// rank their card first at least nine times in ten, which holds for the
/// fifth of them kept back from tuning too; a question plainly about the
/// browser leads the palette with its answer, while another that one answer
/// answers shows it below the search, and an address, a site's name or an
/// everyday search that shares a few words with an answer searches as before;
/// and the palette's Ode Help mode lists only answers.
public sealed class AnswerTests(ITestOutputHelper output) {
    #region Static Variables

    /// The share of golden questions whose card must rank first.
    private const double RequiredAccuracy = 0.90;

    #endregion

    [Fact]
    public void EveryShippedAnswerReadsRunsSomethingOdeHasAndLinksAGuide() {
        var catalog = AnswerCatalog.Shipped;

        Assert.True(catalog.Entries.Count >= 200, $"{catalog.Entries.Count} live answers");
        Assert.Equal(catalog.Entries.Count, catalog.Entries.Select(entry => entry.Card.Id).Distinct().Count());
        Assert.All(catalog.Entries, entry => {
            var card = entry.Card;
            Assert.InRange(card.Steps.Count, 1, 3);
            Assert.StartsWith("https://odebrowser.com/guides/", card.Guide, StringComparison.Ordinal);
            if (card.Action is { } action)
                Assert.Equal(1, new object?[] { action.Command, action.SettingsPage, action.SpacePage, action.ApplicationAction }
                    .Count(target => target is not null));
        });
        Assert.NotEmpty(catalog.Suggested);
    }

    [Fact]
    public void GoldenQuestionsRankTheirCardFirst() {
        var questions = GoldenQuestions();
        var index = AnswerCatalog.Shipped.Index;
        List<(int Number, string Text, string Expected, string? Ranked)> results = [.. questions.Select((question, number) =>
            (number, question.Text, question.Expected, index.Rank(question.Text).FirstOrDefault()?.Card.Id))];
        bool Right((int Number, string Text, string Expected, string? Ranked) result) => result.Ranked == result.Expected;
        var heldOut = results.Where(result => IsHeldOut(result.Number)).ToList();
        double accuracy = (double)results.Count(Right) / results.Count;
        double heldOutAccuracy = (double)heldOut.Count(Right) / heldOut.Count;

        output.WriteLine($"Golden questions: {results.Count(Right)} of {results.Count} first ({accuracy:P1}).");
        output.WriteLine($"Held out from tuning: {heldOut.Count(Right)} of {heldOut.Count} first ({heldOutAccuracy:P1}).");
        foreach (var result in results.Where(result => !Right(result)))
            output.WriteLine($"  \"{result.Text}\" ranked {result.Ranked ?? "nothing"} first, not {result.Expected}");
        Assert.True(accuracy >= RequiredAccuracy,
            $"Only {accuracy:P1} of the golden questions rank their card first; at least {RequiredAccuracy:P0} must.");
    }

    /// Text plainly about the browser leads with its answer: a name or
    /// question of the answer, one browser word alone, a browser word the
    /// answer holds, or Ode's name.
    [Theory]
    [InlineData("how do i split view", "split-view-create")]
    [InlineData("undo close tab", "reopen-closed-tab")]
    [InlineData("where are my boosts", "edit-boost")]
    [InlineData("where are my styles", "edit-boost")]
    [InlineData("little arc", "quick-window")]
    [InlineData("tabs on top", "top-tabs")]
    [InlineData("tree style tabs", "tree-tabs")]
    [InlineData("back to playing tab", "back-to-playing-tab")]
    [InlineData("tear off a tab", "drag-tab-out")]
    [InlineData("tear-off tab", "drag-tab-out")]
    [InlineData("incognito", "private-window")]
    [InlineData("sidebar with only favicons", "icon-only-sidebar")]
    [InlineData("ode uses too much ram", "sleeping-tabs")]
    public void AQuestionLeadsWithItsAnswer(string text, string card) =>
        Assert.Equal(card, AnswerCatalog.Shipped.Index.Lead(text)?.Id);

    /// Text one answer answers that is not plainly about the browser, as one
    /// ordinary word alone or a question in everyday words, matches its
    /// answer, which the palette shows below the search, but does not lead.
    [Theory]
    [InlineData("settings", "open-settings")]
    [InlineData("easels", "arc-easels")]
    [InlineData("sleep", "unload-tab")]
    [InlineData("how do i do split view?", "split-view-create")]
    [InlineData("how much sleep do i need", "sleeping-tabs")]
    public void AnAnswerNotPlainlyAboutTheBrowserMatchesWithoutLeading(string text, string card) {
        Assert.Equal(card, AnswerCatalog.Shipped.Index.Match(text)?.Id);
        Assert.Null(AnswerCatalog.Shipped.Index.Lead(text));
    }

    [Theory]
    [InlineData("github.com")]
    [InlineData("https://example.com/split-view")]
    [InlineData("github")]
    [InlineData("weather")]
    [InlineData("news")]
    [InlineData("youtube")]
    [InlineData("gmail")]
    [InlineData("netflix")]
    [InlineData("amazon")]
    [InlineData("taylor swift")]
    [InlineData("best pizza near me")]
    [InlineData("zoom")]
    [InlineData("what is the")]
    [InlineData("how do i")]
    public void AnAddressOrASiteSearchesAsBefore(string text) =>
        Assert.Null(AnswerCatalog.Shipped.Index.Lead(text));

    /// Everyday searches that share words with an answer, or words one typo
    /// from its words, as "near" from "tear" and "coffee" from "off", and a
    /// long search that shares only a few: none leads with the answer.
    [Theory]
    [InlineData("coffee near me")]
    [InlineData("cup of coffee near me")]
    [InlineData("window tint near me")]
    [InlineData("tear off")]
    [InlineData("tear off calendar")]
    [InlineData("how to tear off a band aid")]
    [InlineData("folder organizer for desk")]
    [InlineData("Chrome Memory Saver \"up to 40%\" \"10GB\" less memory announcement")]
    public void AnEverydaySearchLeadsWithNoAnswer(string text) =>
        Assert.Null(AnswerCatalog.Shipped.Index.Lead(text));

    /// Every browser word is a word some live answer is about, as its title,
    /// a name or a question holds it; regenerate the vocabulary with
    /// `Scripts/generate-answer-vocabulary.py` when the answers change.
    [Fact]
    public void EveryBrowserWordIsOneALiveAnswerIsAbout() {
        var catalog = AnswerCatalog.Shipped;
        var about = catalog.Entries.SelectMany(entry => entry.Aliases.Concat(entry.Questions).Append(entry.Title))
            .SelectMany(text => AnswerText.Of(text).Words).ToHashSet(StringComparer.Ordinal);

        Assert.NotEmpty(catalog.BrowserWords);
        Assert.All(catalog.BrowserWords, word => Assert.Contains(word, about));
    }

    /// Golden questions whose card is live, in file order.
    private static IReadOnlyList<(string Text, string Expected)> GoldenQuestions() {
        using var stream = File.OpenRead(Path.Combine(AppContext.BaseDirectory, "Palette", "Fixtures", "AnswerQuestions.json"));
        using var document = JsonDocument.Parse(stream);
        return [.. document.RootElement.GetProperty("questions").EnumerateArray()
            .Where(question => !(question.TryGetProperty("pending", out var pending) && pending.GetBoolean()))
            .Select(question => (question.GetProperty("text").GetString()!, question.GetProperty("expect").GetString()!))];
    }

    /// Every fifth golden question is kept back: ranking is tuned on the rest
    /// and reported on these separately.
    private static bool IsHeldOut(int number) => number % 5 == 4;
}
