import Foundation

struct HistoryPoint: Identifiable {
    let id: UUID
    let date: Date
    let value: Double
    let segment: Int
    let isolated: Bool
}

enum ChartHistory {
    // Preserve extrema while bounding dense, contiguous series. Never bridge missing data.
    static func points(_ samples: [Sample], key: KeyPath<Sample, Double?>, maxGap: TimeInterval, budget: Int = 600) -> [HistoryPoint] {
        let bucket = max(1, (samples.count + max(1,budget/2) - 1) / max(1,budget/2))
        var groups: [[(Sample, Double)]] = []
        var current: [(Sample, Double)] = []
        for sample in samples {
            guard let value = sample[keyPath:key], value.isFinite else {
                if !current.isEmpty { groups.append(current); current = [] }
                continue
            }
            if let last = current.last, sample.date.timeIntervalSince(last.0.date) > maxGap {
                groups.append(current); current = []
            }
            current.append((sample,value))
        }
        if !current.isEmpty { groups.append(current) }
        var result: [HistoryPoint] = []
        for (segment,group) in groups.enumerated() {
            var indices: Set<Int> = [0, group.count-1]
            for start in stride(from:0,to:group.count,by:bucket) {
                let end = min(start+bucket,group.count)
                var low = start
                var high = start
                for i in start..<end {
                    if group[i].1 < group[low].1 { low = i }
                    if group[i].1 > group[high].1 { high = i }
                }
                indices.insert(low); indices.insert(high)
            }
            for i in indices.sorted() {
                let (sample,value) = group[i]
                result.append(HistoryPoint(id:sample.id,date:sample.date,value:value,segment:segment,isolated:group.count == 1))
            }
        }
        return result
    }
    static func nearest(_ samples: [Sample], to date: Date) -> Sample? {
        guard !samples.isEmpty else { return nil }
        var low = 0
        var high = samples.count
        while low < high {
            let mid = low + (high-low)/2
            if samples[mid].date < date { low = mid+1 } else { high = mid }
        }
        if low == 0 { return samples[0] }
        if low == samples.count { return samples[low-1] }
        return abs(samples[low].date.timeIntervalSince(date)) < abs(samples[low-1].date.timeIntervalSince(date)) ? samples[low] : samples[low-1]
    }
}
