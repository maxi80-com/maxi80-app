import Foundation
// `@Observable` comes from Observation; imported explicitly for the Android cross-compile (see
// `FeatureFlags`).
import Observation
import SkipFuse

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

private let logger = Logger(subsystem: "com.stormacq.maxi80", category: "CampaignCovers")

/// The seasonal covers currently on offer, read from the `campaigns.json` manifest the backend points
/// to in its `/station` response (`Station.campaignsUrl`).
///
/// A *campaign* is a named set of cover images with an optional date window. While at least one cover
/// is available, those covers replace the bundled generic ones for coverless songs (see
/// `PlaceholderCover.pool`). The covers are downloaded from the manifest's host, so a season can
/// start, change or stop without an app update.
///
/// A cover is offered only once its image has been downloaded successfully, which also warms the URL
/// cache so it shows instantly. Every degraded path leaves the app on its bundled generic covers: no
/// manifest URL, no network, an unreadable manifest, no active campaign, or no image that downloads
/// all give an empty `covers` list. Nothing is persisted; the manifest is fetched fresh at each
/// station load.
///
/// `@Observable` for the same reason as `FeatureFlags`: a view that reads `covers` re-renders when
/// the manifest lands.
@MainActor
@Observable
public final class CampaignCovers {

  /// Process-wide instance, applied by `RadioPlayerCoordinator.loadStation()`.
  public static let shared = CampaignCovers()

  /// The covers of every active campaign whose image downloaded, as generic covers whose `imageName`
  /// is the image's `https://` URL.
  private(set) var covers: [PlaceholderCover] = []

  /// Deliberately not `public`: production code shares `shared`. Tests build their own via
  /// `@testable import`.
  init() {}

  /// Downloads the manifest at `manifestURL`, then each cover image it lists for today, and applies
  /// the covers whose image downloaded. A nil, malformed or non-HTTPS URL, or a failed manifest
  /// download, clears the covers.
  ///
  /// `fetch`, `fetchImage` and `today` are injectable so tests need neither a network nor the real
  /// clock; production passes none of them.
  func refresh(
    manifestURL: String?,
    fetch: @Sendable (URL) async -> Data? = CampaignCovers.download,
    fetchImage: @escaping @Sendable (URL) async -> Data? = CampaignCovers.downloadImage,
    today: String = CampaignManifest.todayInParis()
  ) async {
    guard let manifestURL, let url = URL(string: manifestURL), CampaignManifest.isHTTPS(url) else {
      apply([])
      return
    }
    guard let data = await fetch(url) else {
      logger.notice("campaign manifest unavailable, showing bundled covers only")
      apply([])
      return
    }
    let wanted = CampaignManifest.activeCoverURLs(from: data, manifestURL: url, today: today)
    apply(await Self.downloadable(wanted, using: fetchImage))
  }

  private func apply(_ urls: [String]) {
    let incoming = urls.map(PlaceholderCover.remote)
    // Skip identical lists: every station load would otherwise invalidate observers.
    guard incoming != covers else { return }
    covers = incoming
    logger.info("campaign covers applied: \(incoming.count)")
  }

  /// The subset of `urls` whose image downloads, in the original order. Downloads run together.
  private nonisolated static func downloadable(
    _ urls: [String], using fetchImage: @escaping @Sendable (URL) async -> Data?
  ) async -> [String] {
    await withTaskGroup(of: (Int, Bool).self) { group in
      for (index, text) in urls.enumerated() {
        group.addTask {
          guard let url = URL(string: text), let data = await fetchImage(url) else {
            return (index, false)
          }
          return (index, !data.isEmpty)
        }
      }
      var ok = Set<Int>()
      for await (index, success) in group where success { ok.insert(index) }
      return urls.enumerated().filter { ok.contains($0.offset) }.map(\.element)
    }
  }

  /// The production manifest fetch: a plain GET with a short timeout, accepting only a small 200
  /// response. A slow or oversized manifest costs the seasonal covers, never the launch.
  static let download: @Sendable (URL) async -> Data? = { url in
    await get(url, maxBytes: CampaignManifest.maxManifestBytes)
  }

  /// The production image fetch: like `download`, with room for a full-size cover.
  static let downloadImage: @Sendable (URL) async -> Data? = { url in
    await get(url, maxBytes: CampaignManifest.maxImageBytes)
  }

  private nonisolated static func get(_ url: URL, maxBytes: Int) async -> Data? {
    var request = URLRequest(url: url)
    request.timeoutInterval = 8
    guard let (data, response) = try? await URLSession.shared.data(for: request),
      let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= maxBytes
    else { return nil }
    return data
  }
}

/// The wire format of `campaigns.json` and the rules for reading it. Pure functions of their inputs:
/// no clock, network or global state, so every rule is testable on its own.
///
/// ```json
/// { "version": 1,
///   "campaigns": [
///     { "id": "fetes-2026", "enabled": true, "start": "2026-12-15", "end": "2027-01-04",
///       "covers": ["images/fetes-2026/noel.png"] } ] }
/// ```
///
/// Cover paths are relative to the manifest and must stay on its host, so a manifest can only ever
/// point the app at images served from the place it came from.
enum CampaignManifest {

  /// Largest manifest accepted, in bytes. The real one is well under 2 KB.
  static let maxManifestBytes = 64 * 1024
  /// Largest cover image accepted, in bytes. The real ones are about 700 KB.
  static let maxImageBytes = 4 * 1024 * 1024
  /// Most covers read from one manifest, so a runaway file cannot flood the cover pool.
  static let maxCovers = 24

  struct Campaign: Decodable, Equatable {
    let id: String
    let enabled: Bool
    /// First day shown, `yyyy-MM-dd`. `nil` means no lower bound.
    let start: String?
    /// Last day shown (inclusive), `yyyy-MM-dd`. `nil` means no upper bound.
    let end: String?
    let covers: [String]

    private enum CodingKeys: String, CodingKey {
      case id, enabled, start, end, covers
    }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      id = try container.decode(String.self, forKey: .id)
      enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
      start = try container.decodeIfPresent(String.self, forKey: .start)
      end = try container.decodeIfPresent(String.self, forKey: .end)
      covers = try container.decodeIfPresent([String].self, forKey: .covers) ?? []
    }

    /// Whether this campaign shows its covers on `day` (`yyyy-MM-dd`). A date that is present but
    /// not a valid `yyyy-MM-dd` makes the campaign inactive: better to miss a season than to show it
    /// with no end.
    func isActive(on day: String) -> Bool {
      guard enabled else { return false }
      if let start {
        guard CampaignManifest.isDay(start), day >= start else { return false }
      }
      if let end {
        guard CampaignManifest.isDay(end), day <= end else { return false }
      }
      return true
    }
  }

  /// Decodes one campaign and turns a malformed one into `nil` instead of failing its siblings.
  private struct LossyCampaign: Decodable {
    let campaign: Campaign?
    init(from decoder: any Decoder) throws {
      campaign = try? Campaign(from: decoder)
    }
  }

  private struct Document: Decodable {
    let campaigns: [LossyCampaign]
  }

  /// The absolute image URLs of every active campaign in `data`, in manifest order. Empty when the
  /// manifest cannot be read.
  static func activeCoverURLs(from data: Data, manifestURL: URL, today: String) -> [String] {
    guard isHTTPS(manifestURL),
      let document = try? JSONDecoder().decode(Document.self, from: data)
    else { return [] }

    var urls: [String] = []
    for campaign in document.campaigns.compactMap(\.campaign) where campaign.isActive(on: today) {
      for path in campaign.covers {
        if let url = resolve(path, against: manifestURL) { urls.append(url) }
      }
    }
    return Array(urls.prefix(maxCovers))
  }

  /// `path` resolved against the manifest URL, or `nil` unless the result is an HTTPS URL on the
  /// manifest's own host.
  static func resolve(_ path: String, against manifestURL: URL) -> String? {
    // Rejects absolute URLs, scheme-relative URLs (`//host/x`), backslashes and parent-directory
    // hops before resolving, rather than relying on the resolved host check alone.
    guard !path.isEmpty, !path.contains(":"), !path.hasPrefix("/"), !path.contains("\\"),
      !path.contains("..")
    else { return nil }
    guard let resolved = URL(string: path, relativeTo: manifestURL)?.absoluteURL,
      isHTTPS(resolved), resolved.host == manifestURL.host
    else { return nil }
    return resolved.absoluteString
  }

  static func isHTTPS(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" && url.host != nil
  }

  /// Whether `text` is exactly `yyyy-MM-dd` (shape only; calendar validity is the publisher's job,
  /// checked by `scripts/campaigns/validate.py`).
  static func isDay(_ text: String) -> Bool {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2 else {
      return false
    }
    return parts.allSatisfy { part in part.allSatisfy { $0 >= "0" && $0 <= "9" } }
  }

  /// Today's date as `yyyy-MM-dd` in Paris, the station's time zone, so a campaign starts and ends
  /// at the same moment for every listener.
  static func todayInParis(now: Date = Date()) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
    let parts = calendar.dateComponents([.year, .month, .day], from: now)
    let year = parts.year ?? 1970
    let month = parts.month ?? 1
    let day = parts.day ?? 1
    return zeroPadded(year, 4) + "-" + zeroPadded(month, 2) + "-" + zeroPadded(day, 2)
  }

  private static func zeroPadded(_ value: Int, _ width: Int) -> String {
    let text = String(value)
    return String(repeating: "0", count: max(0, width - text.count)) + text
  }
}
