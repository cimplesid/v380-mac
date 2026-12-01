import SwiftUI
import V380

// Recordings pieces shared by the Mac and iPhone apps (IconButton is defined per platform).

struct DayNavigator: View {
    @ObservedObject var playback: PlaybackController

    var body: some View {
        HStack(spacing: 4) {
            IconButton(symbol: "chevron.left", help: "Previous day") { shift(-1) }
            DatePicker("", selection: Binding(get: { playback.day }, set: { playback.loadDay($0) }),
                       in: ...Date(), displayedComponents: .date)
                .labelsHidden()
                #if os(macOS)
                .datePickerStyle(.field).frame(width: 110)
                #else
                .datePickerStyle(.compact)
                #endif
            IconButton(symbol: "chevron.right", help: "Next day") { shift(1) }
                .disabled(Calendar.current.isDateInToday(playback.day))
            IconButton(symbol: "arrow.clockwise", help: "Refresh list") { playback.reloadList() }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
    }

    private func shift(_ days: Int) {
        if let d = Calendar.current.date(byAdding: .day, value: days, to: playback.day) { playback.loadDay(d) }
    }
}

/// 24-hour strip of the day's recordings. Click or drag to play from that time.
struct DayTimeline: View {
    @ObservedObject var playback: PlaybackController
    @State private var hoverTime: UInt32?

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let dayStart = playback.dayStart
            let x: (UInt32) -> CGFloat = { t in CGFloat(Double(Int64(t) - Int64(dayStart)) / 86400) * w }

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.12))
                    .frame(height: 14).offset(y: 2)

                ForEach(playback.segments) { seg in
                    Rectangle().fill(SegmentColor.of(seg))
                        .frame(width: max(1.5, x(seg.end) - x(seg.start)), height: 14)
                        .offset(x: x(seg.start), y: 2)
                }

                ForEach([0, 3, 6, 9, 12, 15, 18, 21], id: \.self) { h in
                    Text(String(format: "%02d", h))
                        .font(.system(size: 9).monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                        .offset(x: CGFloat(h) / 24 * w + 2, y: 17)
                }

                if playback.current != nil {
                    Rectangle().fill(.white).frame(width: 2, height: 20)
                        .offset(x: x(playback.position) - 1, y: -1)
                }

                if let t = hoverTime {
                    Text(PlaybackController.timeString(t))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.white)
                        .padding(.horizontal, 4).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 3))
                        .offset(x: min(max(0, x(t) - 24), w - 52), y: -18)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hoverTime = time(at: p.x, width: w, dayStart: dayStart)
                case .ended: hoverTime = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in hoverTime = time(at: v.location.x, width: w, dayStart: dayStart) }
                .onEnded { v in playback.play(at: time(at: v.location.x, width: w, dayStart: dayStart)) })
        }
    }

    private func time(at px: CGFloat, width: CGFloat, dayStart: UInt32) -> UInt32 {
        dayStart + UInt32(min(max(0, px / width), 0.99999) * 86400)
    }
}

struct SegmentList: View {
    @ObservedObject var playback: PlaybackController

    var body: some View {
        ScrollViewReader { proxy in
            List(playback.segments.reversed()) { seg in
                Button { playback.play(seg) } label: {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(SegmentColor.of(seg)).frame(width: 4, height: 26)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(PlaybackController.timeString(seg.start)) – \(PlaybackController.timeString(seg.end))")
                                .font(.callout.monospacedDigit())
                            Text(Self.describe(seg)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(seg == playback.current ? Color.accentColor.opacity(0.35) : Color.clear)
                .id(seg.id)
            }
            .scrollContentBackground(.hidden)
            .background(.ultraThinMaterial.opacity(0.9))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .padding(.leading, 10).padding(.bottom, 8)
            .onAppear { if let c = playback.current { proxy.scrollTo(c.id, anchor: .center) } }
        }
    }

    static func describe(_ seg: RecordingSegment) -> String {
        let minutes = Int(seg.duration) / 60, seconds = Int(seg.duration) % 60
        let length = minutes > 0 ? "\(minutes) min \(seconds) s" : "\(seconds) s"
        switch seg.kind {
        case .motion: return "Motion · \(length)"
        case .alarm: return "Alarm · \(length)"
        default: return length
        }
    }
}

enum SegmentColor {
    static func of(_ seg: RecordingSegment) -> Color {
        switch seg.kind {
        case .motion: return .orange
        case .alarm: return .red
        default: return Color(red: 0.35, green: 0.62, blue: 1.0)
        }
    }
}
