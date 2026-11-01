import Foundation
import HealthKit
import os

private let log = Logger(subsystem: "app.gubernos", category: "health")

// Apple Health → the habits that take it (gubernos: a habit's `auto: health:<metric>`). The page asks for some days and
// metrics (op "health"); this reads HealthKit and answers per day:
//   steps, energy (active kcal), water (ml), daylight / mindful / workout (minutes) — the day's totals;
//   wake    — when the night's sleep ended that morning (minutes after the day's midnight);
//   bedtime — when sleep began that evening (minutes after the day's midnight; after midnight > 1440).
// The first call asks the owner for access (iOS shows which data); a metric without data or without access is left out.
// The one thing written: mindful minutes — the finished countdowns of habits filled in from Health (auto: health:mindful,
// gubernos GET /api/timers/health), as mindful sessions, so Health counts them (logMindful).
@MainActor
final class Health {
  static let shared = Health()
  private let store = HKHealthStore()
  private var asked = false

  private func quantity(_ id: HKQuantityTypeIdentifier) -> HKQuantityType { HKQuantityType(id) }
  private var readTypes: Set<HKObjectType> {
    var s: Set<HKObjectType> = [quantity(.stepCount), quantity(.activeEnergyBurned), quantity(.dietaryWater),
                                HKCategoryType(.mindfulSession), HKCategoryType(.sleepAnalysis), HKObjectType.workoutType()]
    if #available(iOS 17.0, *) { s.insert(quantity(.timeInDaylight)) }
    return s
  }

  private func authorize() async throws {
    guard HKHealthStore.isHealthDataAvailable() else { throw NSError(domain: "Health", code: 1, userInfo: [NSLocalizedDescriptionKey: "Health isn't available on this device"]) }
    if !asked { try await store.requestAuthorization(toShare: [HKCategoryType(.mindfulSession)], read: readTypes); asked = true }
  }

  func read(dates: [String], metrics: [String]) async throws -> [String: [String: Double]] {
    try await authorize()
    if metrics.contains("mindful") { await logMindful() } // so the totals read below include them
    let fmt = DateFormatter(); fmt.locale = Locale(identifier: "en_US_POSIX"); fmt.dateFormat = "yyyy-MM-dd"
    let cal = Calendar.current
    var out: [String: [String: Double]] = [:]
    for d in dates {
      guard let start = fmt.date(from: d).map({ cal.startOfDay(for: $0) }), let end = cal.date(byAdding: .day, value: 1, to: start) else { continue }
      var day: [String: Double] = [:]
      for m in Set(metrics) {
        let v: Double?
        switch m {
        case "steps": v = await sum(.stepCount, .count(), start, end)
        case "energy": v = await sum(.activeEnergyBurned, .kilocalorie(), start, end)
        case "water": v = await sum(.dietaryWater, .literUnit(with: .milli), start, end)
        case "daylight": if #available(iOS 17.0, *) { v = await sum(.timeInDaylight, .minute(), start, end) } else { v = nil }
        case "mindful": v = await minutes(of: HKCategoryType(.mindfulSession), start, end)
        case "workout": v = await minutes(of: .workoutType(), start, end)
        case "wake": // the latest end of sleep between 18:00 the evening before and 14:00
          v = await sleepEdge(cal.date(byAdding: .hour, value: -6, to: start)!, cal.date(byAdding: .hour, value: 14, to: start)!, latestEnd: true).map { $0.timeIntervalSince(start) / 60 }
        case "bedtime": // the earliest start of sleep between 18:00 and 10:00 the next morning
          v = await sleepEdge(cal.date(byAdding: .hour, value: 18, to: start)!, cal.date(byAdding: .hour, value: 34, to: start)!, latestEnd: false).map { $0.timeIntervalSince(start) / 60 }
        default: v = nil
        }
        if let v, v.isFinite { day[m] = (v * 10).rounded() / 10 }
      }
      out[d] = day
    }
    return out
  }

  // ---------- mindful minutes from the habit timers ----------
  // Each session is written once (its timer id is the sample's sync identifier, and the ids written are kept); a timer
  // cancelled afterwards takes its session back. Called before reading Health and when the watch asks for the day.
  private let writtenKey = "mindfulWritten"
  private var busy = false
  func logMindful() async {
    guard !busy, HKHealthStore.isHealthDataAvailable(), store.authorizationStatus(for: HKCategoryType(.mindfulSession)) == .sharingAuthorized,
          let r = await Mac.call("GET", "/api/timers/health", timeout: 6), r.code == 200,
          let list = (try? JSONSerialization.jsonObject(with: r.data) as? [String: Any])?["sessions"] as? [[String: Any]] else { return }
    busy = true; defer { busy = false }
    var written = UserDefaults.standard.stringArray(forKey: writtenKey) ?? []
    let iso = ISO8601DateFormatter(), isoMs = ISO8601DateFormatter()
    isoMs.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = { (s: Any?) in (s as? String).flatMap { isoMs.date(from: $0) ?? iso.date(from: $0) } }
    for s in list {
      guard let id = s["id"] as? String else { continue }
      if s["cancelled"] as? Bool == true {
        guard written.contains(id) else { continue }
        let pred = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: ["gubernos-timer-\(id)"])
        if (try? await store.deleteObjects(of: HKCategoryType(.mindfulSession), predicate: pred)) != nil { written.removeAll { $0 == id } }
        continue
      }
      guard !written.contains(id), let start = date(s["start"]), let end = date(s["end"]), end > start else { continue }
      let sample = HKCategorySample(type: HKCategoryType(.mindfulSession), value: HKCategoryValue.notApplicable.rawValue, start: start, end: end,
                                    metadata: [HKMetadataKeySyncIdentifier: "gubernos-timer-\(id)", HKMetadataKeySyncVersion: 1,
                                               HKMetadataKeyExternalUUID: id])
      do { try await store.save(sample); written.append(id) } catch { log.error("mindful \(id, privacy: .public): \(error.localizedDescription, privacy: .public)") }
    }
    UserDefaults.standard.set(Array(written.suffix(200)), forKey: writtenKey)
  }

  private func sum(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ start: Date, _ end: Date) async -> Double? {
    await withCheckedContinuation { cont in
      let q = HKStatisticsQuery(quantityType: quantity(id), quantitySamplePredicate: HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate),
                                options: .cumulativeSum) { _, stats, _ in cont.resume(returning: stats?.sumQuantity()?.doubleValue(for: unit)) }
      store.execute(q)
    }
  }

  private func samples(_ type: HKSampleType, _ start: Date, _ end: Date) async -> [HKSample] {
    await withCheckedContinuation { cont in
      let q = HKSampleQuery(sampleType: type, predicate: HKQuery.predicateForSamples(withStart: start, end: end, options: []),
                            limit: HKObjectQueryNoLimit, sortDescriptors: nil) { _, s, _ in cont.resume(returning: s ?? []) }
      store.execute(q)
    }
  }

  // total minutes of sessions (mindful, workouts) inside the day
  private func minutes(of type: HKSampleType, _ start: Date, _ end: Date) async -> Double? {
    let s = await samples(type, start, end)
    if s.isEmpty { return nil }
    return s.reduce(0) { $0 + min($1.endDate, end).timeIntervalSince(max($1.startDate, start)) } / 60
  }

  // asleep samples only (not "in bed" or "awake"), from any source (Watch, Oura via Health, …)
  private func sleepEdge(_ from: Date, _ to: Date, latestEnd: Bool) async -> Date? {
    let asleep = await samples(HKCategoryType(.sleepAnalysis), from, to).compactMap { $0 as? HKCategorySample }.filter { s in
      if #available(iOS 16.0, *) { return HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue).contains(s.value) }
      return s.value == HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue
    }
    if asleep.isEmpty { return nil }
    return latestEnd ? asleep.map(\.endDate).filter { $0 <= to }.max() : asleep.map(\.startDate).filter { $0 >= from }.min()
  }
}
