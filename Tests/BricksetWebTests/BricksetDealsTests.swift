import Foundation
import Testing
@testable import BricksetWeb

struct BricksetDealsTests {
    private let page = """
        <table><tr><td class='disc'>10%</td></tr><tr>
        <td><h3><a>Train &amp; Station</a></h3><div class='tags'>
        <a>12345-1</a> <a>City</a> <a class='subtheme'>Trains</a> <a class='year'>2025</a></div></td>
        <td class='vendor'></td><td class='disc'>25%</td><td>
        <span class='price'><a href='https://www.amazon.de/dp/123'>1.200,99 €</a></span><br>
        <span class='originalprice'><a>1.600,00 €</a></span></td></tr></table>
        """
    private let next = "<a href='/buy/country-DE/vendor-amazon/order-percentdiscount/page-2'>2</a>"

    @Test func parsesListing() throws {
        let result = try BricksetDeals.parse(page)
        #expect(!result.hasSecondPage)
        let url = try #require(URL(string: "https://www.amazon.de/dp/123"))
        #expect(result.deals == [RetailDeal(id: "12345-1", name: "Train & Station", theme: "City",
                                          price: 1200.99, retail: 1600, url: url, year: 2025)])
    }

    @Test func combinesPagesBySetNumber() async throws {
        let deals = try await BricksetDeals.fetch(country: "DE") { url in
            #expect(url.path.contains("country-DE/vendor-amazon/order-percentdiscount"))
            if url.lastPathComponent != "page-2" { return page + next }
            return page + page.replacing("12345-1", with: "12346-1").replacing("<a class='year'>2025</a>", with: "")
                .replacing("1.200,99 €", with: "$1,200.00").replacing("1.600,00 €", with: "$1,600")
        }
        #expect(deals.map(\.id) == ["12345-1", "12346-1"])
        #expect(deals.last?.year == nil)
        #expect(deals.last?.discount == 0.25)
    }

    @Test func invalidSecondPageFailsWholeRefresh() async {
        await #expect(throws: URLError(.cannotParseResponse)) {
            try await BricksetDeals.fetch(country: "DE") { url in
                url.lastPathComponent == "page-2" ? "<html>Challenge</html>" : page + next
            }
        }
    }

    @Test(arguments: ["0", "1", "1.600", "1.700", "unknown"])
    func invalidPricesDoNotReplaceCache(_ price: String) {
        #expect(throws: URLError(.cannotParseResponse)) {
            try BricksetDeals.parse(page.replacing("1.200,99 €", with: price))
        }
    }
}
