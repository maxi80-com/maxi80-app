import Foundation
import Testing

@testable import Maxi80
@testable import Maxi80Model
@testable import Maxi80Services

/// Tests for the seasonal covers: how `campaigns.json` is read, which campaigns are active on a given
/// day, how covers join the generic pool, and how a downloaded cover reaches the carousel and the
/// system Now Playing card.
@Suite("Campaign covers")
struct CampaignCoversTests {

  private static let manifestURL = "https://cdn.example.com/campaigns/campaigns.json"
  private static let noel = "https://cdn.example.com/campaigns/images/fetes/noel.png"
  private static let year = "https://cdn.example.com/campaigns/images/fetes/year.png"

  private static let manifest = """
    {
      "version": 1,
      "campaigns": [
        { "id": "fetes", "enabled": true, "start": "2026-12-15", "end": "2027-01-04",
          "covers": ["images/fetes/noel.png", "images/fetes/year.png"] },
        { "id": "off", "enabled": false, "covers": ["images/off/a.png"] },
        { "id": "later", "start": "2027-06-01", "covers": ["images/later/a.png"] }
      ]
    }
    """

  private func coverURLs(_ json: String = manifest, today: String) -> [String] {
    CampaignManifest.activeCoverURLs(
      from: Data(json.utf8), manifestURL: URL(string: Self.manifestURL)!, today: today)
  }

  // MARK: - Which campaigns are active

  @Test("An enabled campaign inside its window offers its covers, resolved against the manifest")
  func activeInsideWindow() {
    #expect(coverURLs(today: "2026-12-20") == [Self.noel, Self.year])
  }

  @Test("The first and last day of the window are both inside it")
  func windowBoundsAreInclusive() {
    #expect(coverURLs(today: "2026-12-15") == [Self.noel, Self.year])
    #expect(coverURLs(today: "2027-01-04") == [Self.noel, Self.year])
  }

  @Test("Before the start and after the end, nothing is offered")
  func outsideWindow() {
    #expect(coverURLs(today: "2026-12-14").isEmpty)
    #expect(coverURLs(today: "2027-01-05").isEmpty)
  }

  @Test("A campaign with enabled false is never offered, whatever the date")
  func disabledCampaign() {
    let json = #"{ "campaigns": [ { "id": "x", "enabled": false, "covers": ["a.png"] } ] }"#
    #expect(coverURLs(json, today: "2026-12-20").isEmpty)
  }

  @Test("A campaign with no dates is always on, and enabled defaults to true")
  func openEndedCampaign() {
    let json = #"{ "campaigns": [ { "id": "x", "covers": ["a.png"] } ] }"#
    #expect(coverURLs(json, today: "2030-01-01") == ["https://cdn.example.com/campaigns/a.png"])
  }

  @Test("A date that is not yyyy-MM-dd turns the campaign off instead of leaving it on forever")
  func malformedDateDisablesCampaign() {
    let json = #"{ "campaigns": [ { "id": "x", "end": "soon", "covers": ["a.png"] } ] }"#
    #expect(coverURLs(json, today: "2026-12-20").isEmpty)
  }

  // MARK: - Reading the manifest

  @Test("One malformed campaign does not cost the others")
  func malformedCampaignIsSkipped() {
    let json = """
      { "campaigns": [ { "enabled": true, "covers": ["bad.png"] },
                       { "id": "ok", "covers": ["good.png"] } ] }
      """
    #expect(coverURLs(json, today: "2026-12-20") == ["https://cdn.example.com/campaigns/good.png"])
  }

  @Test("An unreadable manifest offers nothing")
  func unreadableManifest() {
    #expect(coverURLs("not json", today: "2026-12-20").isEmpty)
    #expect(coverURLs(#"{ "campaigns": "none" }"#, today: "2026-12-20").isEmpty)
    #expect(coverURLs("{}", today: "2026-12-20").isEmpty)
  }

  @Test("A manifest never offers more than the cap")
  func coverCap() {
    let covers = (0..<100).map { "\"c\($0).png\"" }.joined(separator: ",")
    let json = #"{ "campaigns": [ { "id": "x", "covers": [\#(covers)] } ] }"#
    #expect(coverURLs(json, today: "2026-12-20").count == CampaignManifest.maxCovers)
  }

  // MARK: - Where covers may come from

  @Test("Covers that leave the manifest's host or folder are refused")
  func unsafePathsAreRefused() {
    let manifest = URL(string: Self.manifestURL)!
    let refused = [
      "https://evil.example.org/a.png", "//evil.example.org/a.png", "http://cdn.example.com/a.png",
      "/a.png", "../a.png", "images/../../a.png", "images\\a.png", "file:///etc/passwd", "",
      "javascript:alert(1)",
    ]
    for path in refused {
      #expect(CampaignManifest.resolve(path, against: manifest) == nil, "\(path) was accepted")
    }
  }

  @Test("A relative path resolves next to the manifest")
  func relativePathResolves() {
    let manifest = URL(string: Self.manifestURL)!
    #expect(
      CampaignManifest.resolve("images/a.png", against: manifest)
        == "https://cdn.example.com/campaigns/images/a.png")
  }

  @Test("A manifest served over plain HTTP is not used")
  func httpManifestIsRefused() {
    let manifest = URL(string: "http://cdn.example.com/campaigns/campaigns.json")!
    let urls = CampaignManifest.activeCoverURLs(
      from: Data(Self.manifest.utf8), manifestURL: manifest, today: "2026-12-20")
    #expect(urls.isEmpty)
  }

  @Test("Day strings are recognised by shape")
  func dayShape() {
    #expect(CampaignManifest.isDay("2026-12-15"))
    for bad in ["2026-1-5", "26-12-15", "2026/12/15", "2026-12-1a", "", "2026-12-15T00:00"] {
      #expect(!CampaignManifest.isDay(bad), "\(bad) was accepted")
    }
  }

  @Test("Today in Paris is a yyyy-MM-dd day, in the Paris time zone")
  func todayInParis() {
    // 23:30 UTC on 31 December is already 1 January in Paris.
    let utc = ISO8601DateFormatter().date(from: "2026-12-31T23:30:00Z")!
    #expect(CampaignManifest.todayInParis(now: utc) == "2027-01-01")
    #expect(CampaignManifest.isDay(CampaignManifest.todayInParis()))
  }

  // MARK: - The store and the pool

  private static let png = Data([0x89, 0x50, 0x4E, 0x47])
  private static let manifestData = Data(manifest.utf8)

  @Test("Active campaign covers replace the bundled ones in the pool")
  @MainActor
  func campaignReplacesBundledPool() async {
    let campaigns = CampaignCovers()

    await campaigns.refresh(
      manifestURL: Self.manifestURL, fetch: { _ in Self.manifestData },
      fetchImage: { _ in Self.png }, today: "2026-12-20")

    let names = PlaceholderCover.pool(campaigns: campaigns).map(\.imageName)
    #expect(names == [Self.noel, Self.year])
    #expect(PlaceholderCover.initial(campaigns: campaigns).imageName == Self.noel)
  }

  @Test("With no campaign the pool is exactly the bundled covers")
  @MainActor
  func emptyStoreLeavesBundledPool() {
    let campaigns = CampaignCovers()
    #expect(PlaceholderCover.pool(campaigns: campaigns) == PlaceholderCover.all)
    #expect(PlaceholderCover.initial(campaigns: campaigns) == PlaceholderCover.default)
  }

  @Test("A cover whose image does not download is left out")
  @MainActor
  func undownloadableImageIsSkipped() async {
    let campaigns = CampaignCovers()

    await campaigns.refresh(
      manifestURL: Self.manifestURL, fetch: { _ in Self.manifestData },
      fetchImage: { $0.absoluteString == Self.noel ? nil : Self.png }, today: "2026-12-20")

    #expect(PlaceholderCover.pool(campaigns: campaigns).map(\.imageName) == [Self.year])
  }

  @Test("When no campaign image downloads, the bundled covers are used")
  @MainActor
  func noImageDownloadsFallsBackToBundled() async {
    let campaigns = CampaignCovers()

    await campaigns.refresh(
      manifestURL: Self.manifestURL, fetch: { _ in Self.manifestData },
      fetchImage: { _ in nil }, today: "2026-12-20")

    #expect(campaigns.covers.isEmpty)
    #expect(PlaceholderCover.pool(campaigns: campaigns) == PlaceholderCover.all)
  }

  @Test("No manifest URL, a failed download or an unreadable file all clear the covers")
  @MainActor
  func failuresClearTheCovers() async {
    let campaigns = CampaignCovers()
    await campaigns.refresh(
      manifestURL: Self.manifestURL, fetch: { _ in Self.manifestData },
      fetchImage: { _ in Self.png }, today: "2026-12-20")
    #expect(campaigns.covers.count == 2)

    await campaigns.refresh(
      manifestURL: Self.manifestURL, fetch: { _ in nil }, fetchImage: { _ in Self.png },
      today: "2026-12-20")
    #expect(campaigns.covers.isEmpty)

    await campaigns.refresh(
      manifestURL: Self.manifestURL, fetch: { _ in Self.manifestData },
      fetchImage: { _ in Self.png }, today: "2026-12-20")
    await campaigns.refresh(
      manifestURL: nil, fetch: { _ in Self.manifestData }, fetchImage: { _ in Self.png })
    #expect(campaigns.covers.isEmpty)

    await campaigns.refresh(
      manifestURL: Self.manifestURL, fetch: { _ in Data("oops".utf8) },
      fetchImage: { _ in Self.png }, today: "2026-12-20")
    #expect(campaigns.covers.isEmpty)
  }

  @Test("A manifest URL that is not HTTPS is never fetched")
  @MainActor
  func nonHTTPSManifestIsNotFetched() async {
    let campaigns = CampaignCovers()
    await campaigns.refresh(
      manifestURL: "http://cdn.example.com/campaigns.json",
      fetch: { _ in
        Issue.record("fetched a non-HTTPS manifest")
        return Self.manifestData
      },
      fetchImage: { _ in Self.png },
      today: "2026-12-20")
    #expect(campaigns.covers.isEmpty)
  }

  // MARK: - Showing a downloaded cover

  @Test("A downloaded cover is told apart from a bundled one by its URL")
  func remoteCoverIdentity() {
    #expect(PlaceholderCover.isRemote(Self.noel))
    #expect(!PlaceholderCover.isRemote("NoCover-a"))
    #expect(PlaceholderCover.remote(url: Self.noel).imageName == Self.noel)
  }

  @Test("The carousel loads a downloaded cover by URL, with a bundled cover as its fallback")
  func carouselCover() {
    let remote = Cover.generic(id: "1", imageName: Self.noel)
    #expect(remote.artworkURL == Self.noel)
    #expect(PlaceholderCover.all.map(\.imageName).contains(remote.assetName ?? ""))
    // The same URL always falls back to the same bundled cover.
    #expect(Cover.generic(id: "2", imageName: Self.noel).assetName == remote.assetName)

    let bundled = Cover.generic(id: "3", imageName: "NoCover-a")
    #expect(bundled.artworkURL == nil)
    #expect(bundled.assetName == "NoCover-a")
  }

  @Test("A coverless song given a downloaded cover publishes its URL to Now Playing")
  @MainActor
  func remoteCoverIsPublishedByURL() async {
    let campaigns = CampaignCovers()
    await campaigns.refresh(
      manifestURL: Self.manifestURL, fetch: { _ in Self.manifestData },
      fetchImage: { _ in Self.png }, today: "2026-12-20")
    let publisher = FakeNowPlayingPublisher()
    let (coordinator, _) = makeTestCoordinator(nowPlaying: publisher, campaignCovers: campaigns)
    coordinator.play()

    await coordinator.handleMetadataChanged("Artist - Title")

    let published = publisher.updates.last
    #expect(PlaceholderCover.isRemote(coordinator.nowPlaceholderCover))
    #expect(published?.artworkURL == coordinator.nowPlaceholderCover)
    // There is no bundled asset to name, so the Android drawable lookup is skipped.
    #expect(published?.artworkAssetName == nil)
  }
}
