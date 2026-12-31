import Foundation

public struct GridLayout {
    public let columns: Int, rows: Int
    public var capacity: Int { columns*rows }
    public init(count: Int,width: Double,height: Double,fixed: Int = 0) {
        if fixed>0 {
            columns=min(max(fixed,1),8); rows=max(1,(count+columns-1)/columns)
        } else {
            let count=max(1,count); var best=(1,count),area=0.0
            for c in 1...count {
                let r=(count+c-1)/c
                let cellW=max(1,width/Double(c))
                let cellH=max(1,height/Double(r))
                let fit=min(cellW/1.6,cellH)
                let candidate=fit*fit*1.6
                if candidate>area || (abs(candidate-area)<0.001 && width>=height && c>best.0) { area=candidate; best=(c,r) }
            }
            columns=best.0; rows=best.1
        }
    }
}

/// Auto uses the available space until another row would make the output
/// unreadable. Fit All (-1) and explicit column counts override that limit.
public struct TerminalGridLayout {
    public let columns: Int
    public let height: Double

    public init(count: Int, width: Double, height: Double, preference: Int = 0) {
        let count = max(1, count), width = max(1, width), height = max(1, height)
        let fit = GridLayout(count: count, width: width, height: height)
        let automatic = min(fit.columns, max(1, Int(width / 252)))
        switch preference {
        case -1: columns = fit.columns
        case 2...5: columns = min(count, preference)
        default: columns = automatic
        }
        let rows = (count + columns - 1) / columns
        let available = height / Double(rows)
        let minimum = min(180, width / Double(columns) / 1.65 + 24)
        self.height = preference == -1 ? available : max(available, minimum)
    }
}
