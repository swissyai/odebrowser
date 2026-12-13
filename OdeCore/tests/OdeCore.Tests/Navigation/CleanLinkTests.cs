using OdeCore.Application;
using OdeCore.Contracts;
using OdeCore.Domain;

using Xunit;

namespace OdeCore.Tests;

/// Tracking-parameter cleaning preserves functional queries, encoding, and
/// fragments while stripping universal and Amazon-scoped tracking noise.
public sealed class CleanLinkTests {
    public static TheoryData<string, string, int> Cases => new() {
        {
            "https://example.com/article?utm_source=newsletter&utm_medium=email&utm_campaign=spring&utm_term=swift&utm_content=hero&utm_id=123",
            "https://example.com/article",
            6
        },
        {
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&si=abc123&t=42",
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42",
            1
        },
        {
            "https://example.com/post?fbclid=IwAR1&gclid=EAIa&dclid=CI&msclkid=12&yclid=34&mc_cid=5&mc_eid=6&igsh=7&igshid=8&ref_src=twsrc&ref_url=https%3A%2F%2Ft.co&id=99",
            "https://example.com/post?id=99",
            11
        },
        {
            "https://example.com/form?_hsenc=p2ANq&_hsmi=88&mkt_tok=tok&s_cid=sc&q=ode+browser&page=2",
            "https://example.com/form?q=ode+browser&page=2",
            4
        },
        {
            "https://example.com/item?UTM_SOURCE=caps&%75%74%6d%5f%6d%65%64%69%75%6d=pct&k=hello%20world#section",
            "https://example.com/item?k=hello%20world#section",
            2
        },
        {
            "https://example.com/read?utm_source=rss#:~:text=Hello%20world",
            "https://example.com/read#:~:text=Hello%20world",
            1
        },
        {
            "https://www.amazon.com/dp/B000123?pd_rd_w=abc&pf_rd_p=def&qid=1700000&sr=8-1&ref_=nav&k=keyboard&th=1&psc=1",
            "https://www.amazon.com/dp/B000123?k=keyboard&th=1&psc=1",
            5
        },
        {
            "https://smile.amazon.co.uk/gp/product/B001?pd_rd_r=123&pf_rd_r=456&qid=999&page=3",
            "https://smile.amazon.co.uk/gp/product/B001?page=3",
            3
        },
        {
            "https://amazon.co.jp/s?k=ode&sr=1-1&ref_=nb",
            "https://amazon.co.jp/s?k=ode",
            2
        },
        {
            "https://amazon.com.au/dp/B001?qid=10&id=42",
            "https://amazon.com.au/dp/B001?id=42",
            1
        },
        {
            "https://notamazon.com/search?qid=10&sr=1&ref_=home&pd_rd_w=keep",
            "https://notamazon.com/search?qid=10&sr=1&ref_=home&pd_rd_w=keep",
            0
        },
        {
            "https://amazon.example.com/search?qid=10&sr=1&utm_source=drop",
            "https://amazon.example.com/search?qid=10&sr=1",
            1
        },
        {
            "https://example.com/search?flag&tag=a&tag=b&utm_source=x",
            "https://example.com/search?flag&tag=a&tag=b",
            1
        },
        {
            "mailto:person@example.com?utm_source=mail",
            "mailto:person@example.com?utm_source=mail",
            0
        },
        {
            "file:///Users/test/doc.html?fbclid=123",
            "file:///Users/test/doc.html?fbclid=123",
            0
        },
        {
            "about:blank",
            "about:blank",
            0
        }
    };

    [Theory]
    [MemberData(nameof(Cases))]
    public void TrackingParametersAreStrippedWhileFunctionalQueriesAndFragmentsStay(
        string input, string expectedUrl, int expectedRemovedCount) {
        var domain = CleanLink.Of(input);
        Assert.Equal(expectedUrl, domain.Url);
        Assert.Equal(expectedRemovedCount, domain.RemovedParameterCount);
        Assert.Equal(expectedRemovedCount > 0, domain.WasCleaned);

        var answer = new StandaloneAnswers().Query(new CleanWebLink(input));
        Assert.Equal(expectedUrl, answer.Url);
        Assert.Equal(expectedRemovedCount, answer.RemovedParameterCount);
    }
}
