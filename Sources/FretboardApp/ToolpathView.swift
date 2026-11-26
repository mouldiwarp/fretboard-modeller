import SwiftUI
import simd
import FretboardKit

/// The Toolpath tab: G-code generation with animated playback.
struct ToolpathView: View {
    @EnvironmentObject var store: ModelStore
    @EnvironmentObject var tp: ToolpathStore
    @State private var preset: ViewPreset = .iso
    @State private var presetToken = 0
    @State private var showRapids = true
    @State private var showBoard = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                CNCSettingsPanel().frame(width: 600)
                ZStack {
                    if let path = tp.toolpath {
                        ToolpathViewerHost(toolpath: path, preset: preset, presetToken: presetToken,
                                           showRapids: showRapids, showBoard: showBoard)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .padding(1)
                    } else {
                        VStack(spacing: 8) {
                            Text(tp.isGenerating ? "GENERATING TOOLPATH…" : "NO TOOLPATH YET")
                                .font(Theme.caption(12)).tracking(1.4).foregroundStyle(Theme.dim)
                            if !tp.isGenerating {
                                Text("Press GENERATE in the settings panel.").font(Theme.heading(11)).foregroundStyle(Theme.dim)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .gmCard()
                SummaryPanel().frame(width: 272)
            }
            .padding(10)
            PlaybackBar(enabled: tp.toolpath != nil, playback: tp.playback, preset: $preset, presetToken: $presetToken, showRapids: $showRapids, showBoard: $showBoard)
        }
        .onAppear { if tp.toolpath == nil { tp.generate(params: store.params) } }
    }
}

/// Passes the playback object down so only the viewer redraws as time advances.
struct ToolpathViewerHost: View {
    @EnvironmentObject var tp: ToolpathStore
    let toolpath: Toolpath
    let preset: ViewPreset
    let presetToken: Int
    let showRapids: Bool
    let showBoard: Bool

    var body: some View {
        ToolpathViewerInner(playback: tp.playback, toolpath: toolpath, preset: preset, presetToken: presetToken,
                            showRapids: showRapids, showBoard: showBoard)
    }
}

struct ToolpathViewerInner: View {
    @EnvironmentObject var store: ModelStore
    @EnvironmentObject var tp: ToolpathStore
    @ObservedObject var playback: Playback
    let toolpath: Toolpath
    let preset: ViewPreset
    let presetToken: Int
    let showRapids: Bool
    let showBoard: Bool

    var body: some View {
        // Layout/mesh come from the parameters the toolpath was generated for.
        let params = tp.generatedParams ?? store.params
        let layout = FretboardLayout(params)
        ZStack(alignment: .topLeading) {
            ToolpathViewer(toolpath: toolpath, layout: layout, mesh: MeshCache.mesh(for: params, layout: layout),
                           version: tp.version, showRapids: showRapids, showBoard: showBoard, showNutSlot: tp.showNutSlot,
                           preset: preset, presetToken: presetToken, state: tp.state(at: playback.time))
            HUD(playback: playback, toolpath: toolpath, state: { tp.state(at: $0) }).padding(10)
        }
    }
}

/// Caches the most recent mesh so playback redraws don't rebuild it.
@MainActor
enum MeshCache {
    private static var params: FretboardParameters?
    private static var cached: IndexedMesh?
    static func mesh(for p: FretboardParameters, layout: FretboardLayout) -> IndexedMesh {
        if p == params, let m = cached { return m }
        let m = MeshBuilder.build(layout)
        params = p; cached = m
        return m
    }
}

struct HUD: View {
    @ObservedObject var playback: Playback
    let toolpath: Toolpath
    let state: (Double) -> (index: Int, pos: SIMD3<Double>)?
    /// Subtracted from positions so the readout shows the job's own coordinates.
    var offset: SIMD3<Double> = .zero

    var body: some View {
        let s = state(playback.time).map { (index: $0.index, pos: $0.pos - offset) }
        let move = s.map { toolpath.moves[$0.index] }
        VStack(alignment: .leading, spacing: 6) {
            if let move, let s {
                HStack(spacing: 6) {
                    LedDot(on: true, color: Color(nsColor: opColor(move.op)), size: 7)
                    Text(move.op.title.uppercased()).font(Theme.caption(11)).tracking(1.2)
                    if move.kind == .rapid { LedReadout(text: "RAPID", color: Theme.steel, size: 10) }
                }
                HStack(spacing: 6) {
                    LedReadout(text: String(format: "X %8.2f", s.pos.x), size: 10)
                    LedReadout(text: String(format: "Y %8.2f", s.pos.y), size: 10)
                    LedReadout(text: String(format: "Z %7.2f", s.pos.z), size: 10)
                    LedReadout(text: String(format: "F %4.0f", move.feed), color: Theme.haze, size: 10)
                }
            }
        }
        .padding(8)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Status (shown in the shell's header while this tab is selected)

struct ToolpathStatus: View {
    @EnvironmentObject var store: ModelStore
    @EnvironmentObject var tp: ToolpathStore

    var body: some View {
        let stale = tp.isStale(for: store.params)
        HStack(spacing: 10) {
            LedDot(on: true, color: tp.isGenerating ? Theme.warn : (stale ? Theme.warn : (tp.toolpath == nil ? Theme.danger : Theme.ok)))
            Text(tp.isGenerating ? "GENERATING" : (stale ? "OUT OF DATE" : (tp.toolpath == nil ? "NO TOOLPATH" : "TOOLPATH READY")))
                .font(Theme.caption(10.5)).tracking(1).foregroundStyle(Theme.text.opacity(0.85))
            if let path = tp.toolpath {
                LedReadout(text: GCodeWriter.formatTime(path.totalTime))
                LedReadout(text: "\(path.moves.count) MOVES", color: Theme.haze)
            }
        }
    }
}

// MARK: - Settings

struct CNCSettingsPanel: View {
    @EnvironmentObject var store: ModelStore
    @EnvironmentObject var tp: ToolpathStore

    private func pct(_ b: Binding<Double>) -> Binding<Double> {
        Binding(get: { (b.wrappedValue * 100).rounded() }, set: { b.wrappedValue = $0 / 100 })
    }

    var body: some View {
        let errors = store.params.validate().isEmpty ? tp.settings.validate(for: store.params) : ["Fix the board parameters first."]
        FitToHeight {
            VStack(alignment: .leading, spacing: 10) {
              HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                SectionLabel("Cutter & blank")
                NumberField(title: "Flat end mill", value: $tp.settings.cutterDiameter)
                NumberField(title: "Blank length", value: $tp.settings.stockLength)
                NumberField(title: "Blank width", value: $tp.settings.stockWidth)
                NumberField(title: "Min. blank thickness", value: $tp.settings.stockThickness)
                Text(String(format: "Needs ≥ %.1f mm (board %.1f + %.1f left + 0.5) to leave a roughing pass.",
                            tp.settings.minimumStockThickness(for: store.params), store.params.thickness, tp.settings.roughAllowance))
                    .font(Theme.heading(10.5)).foregroundStyle(Theme.dim)
                NumberField(title: "Heel edge from blank end", value: $tp.settings.stockHeelMargin)
                Text(String(format: "Nut end: %.1f mm of blank beyond the board. Blank is centred on the board.",
                            tp.settings.stockMaxX - FretboardLayout(store.params).xEnd))
                    .font(Theme.heading(10.5)).foregroundStyle(Theme.dim)
                Text(tp.settings.zZero == .spoilboard ? "Z0 is the spoilboard surface. The board bottom is the blank bottom (Z0)." : "Z0 is the top of the blank. The board bottom is the blank bottom.")
                    .font(Theme.heading(10.5)).foregroundStyle(Theme.dim)

                SectionLabel("Machine").padding(.top, 4)
                HStack(spacing: 4) {
                    ForEach(Machine.allCases) { m in
                        LatchButton(title: m.name.uppercased(), on: tp.settings.machine == m) { tp.settings.select(m) }
                    }
                }
                Text("\(tp.settings.machine.controller) G-code. Choosing a machine loads its starting feeds and spindle speed; edit them below.")
                    .font(Theme.heading(10.5)).foregroundStyle(Theme.dim)

                SectionLabel("Machine limits").padding(.top, 4)
                NumberField(title: "Fast travel", value: $tp.settings.rapidFeed, unit: "mm/min")
                NumberField(title: "Max cutting feed", value: $tp.settings.maxCuttingFeed, unit: "mm/min")
                NumberField(title: tp.settings.maxSpindleTitle, value: Binding(get: { Double(tp.settings.maxSpindleRPM) },
                                                                              set: { tp.settings.maxSpindleRPM = max(0, Int($0)) }), unit: "rpm")
                NumberField(title: "Safe Z above stock", value: $tp.settings.safeZ)
                FieldCaption("Z zero (all toolpaths)")
                HStack(spacing: 4) {
                    ForEach(CNCSettings.ZZero.allCases) { z in
                        LatchButton(title: z.title.uppercased(), on: tp.settings.zZero == z) { tp.settings.zZero = z }
                    }
                }

                SectionLabel("Board cutter feeds").padding(.top, 4)
                NumberField(title: "Spindle (0 = machine max)", value: Binding(get: { Double(tp.settings.spindleRPM) },
                                                                               set: { tp.settings.spindleRPM = max(0, Int($0)) }), unit: "rpm")
                LampStepper(title: "Cutter flutes", value: $tp.settings.cutterFlutes, range: 1...6)
                LatchButton(title: "CALCULATE FEEDS (HARDWOOD)", on: false, height: 24) { tp.settings.calculateFeeds() }
                FeedAdvice(checks: tp.settings.boardChecks, extra: tp.settings.depthAlerts)

                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 8) {
                SectionLabel("Roughing")
                NumberField(title: "Depth per pass", value: $tp.settings.roughDepthPerPass)
                NumberField(title: "X/Y feed", value: $tp.settings.roughFeed.xy, unit: "mm/min")
                NumberField(title: "Plunge feed", value: $tp.settings.roughFeed.z, unit: "mm/min")
                NumberField(title: "Material left", value: $tp.settings.roughAllowance)
                NumberField(title: "Surface overlap", value: pct($tp.settings.roughOverlap), unit: "%")
                NumberField(title: "Trench width (× cutter)", value: $tp.settings.trenchWidthFactor, unit: "×")

                SectionLabel("Finishing").padding(.top, 4)
                NumberField(title: "Surface overlap", value: pct($tp.settings.finishOverlap), unit: "%")
                NumberField(title: "X/Y feed", value: $tp.settings.finishFeed.xy, unit: "mm/min")
                NumberField(title: "Plunge feed", value: $tp.settings.finishFeed.z, unit: "mm/min")
                NumberField(title: "Cut into spoilboard", value: $tp.settings.throughCutExtra)

                SectionLabel("Outline").padding(.top, 4)
                HStack(spacing: 4) {
                    LatchButton(title: "CLIMB (CCW)", on: tp.settings.climbOutline) { tp.settings.climbOutline = true }
                    LatchButton(title: "CONVENTIONAL (CW)", on: !tp.settings.climbOutline) { tp.settings.climbOutline = false }
                }
                NumberField(title: "X/Y feed", value: $tp.settings.outlineFeed.xy, unit: "mm/min")
                NumberField(title: "Plunge feed", value: $tp.settings.outlineFeed.z, unit: "mm/min")
                NumberField(title: "Tabs", value: Binding(get: { Double(tp.settings.tabCount) },
                                                           set: { tp.settings.tabCount = max(0, Int($0)) }), unit: "")
                NumberField(title: "Tab width", value: $tp.settings.tabWidth)
                NumberField(title: "Tab height", value: $tp.settings.tabHeight)

                SectionLabel("Other").padding(.top, 4)
                NumberField(title: "Edge margin", value: $tp.settings.edgeMargin)
                NumberField(title: "Outline floor left", value: $tp.settings.outlineFloorAllowance)

                if store.params.fenderNut {
                    SectionLabel("Nut slot (own bit & file)").padding(.top, 4)
                    NumberField(title: "Compression bit (slot width)", value: $tp.settings.nutSlot.bitDiameter)
                    NumberField(title: "Slot depth", value: $tp.settings.nutSlot.depth)
                    NumberField(title: "Depth per pass", value: $tp.settings.nutSlot.depthPerPass)
                    NumberField(title: "Slot feed", value: $tp.settings.nutSlot.feed, unit: "mm/min")
                    NumberField(title: "Slot plunge", value: $tp.settings.nutSlot.plungeFeed, unit: "mm/min")
                    LampStepper(title: "Bit flutes", value: $tp.settings.nutSlot.flutes, range: 1...6)
                    LatchButton(title: "CALCULATE SLOT FEEDS", on: false, height: 24) { tp.settings.calculateNutSlotFeeds() }
                    FeedAdvice(check: tp.settings.nutCheck)
                    NumberField(title: "Spindle (0 = as board)", value: Binding(get: { Double(tp.settings.nutSlot.spindleRPM) },
                                                                               set: { tp.settings.nutSlot.spindleRPM = max(0, Int($0)) }),
                                unit: "rpm")
                }

                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
              }
                if errors.isEmpty {
                    ForEach(tp.settings.warnings(for: store.params), id: \.self) { warn in
                        HStack(alignment: .top, spacing: 6) {
                            LedDot(on: true, color: Theme.warn, size: 6).padding(.top, 3)
                            Text(warn).font(Theme.heading(10.5)).foregroundStyle(Theme.warn)
                        }
                    }
                }
                if !errors.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(errors, id: \.self) { err in
                            HStack(alignment: .top, spacing: 6) {
                                LedDot(on: true, color: Theme.danger, size: 6).padding(.top, 3)
                                Text(err).font(Theme.heading(10.5)).foregroundStyle(Theme.danger)
                            }
                        }
                    }
                }
                HStack(spacing: 8) {
                    BigLampButton(title: tp.isGenerating ? "WORKING…" : "GENERATE", systemImage: "gearshape.2",
                                  enabled: errors.isEmpty && !tp.isGenerating) { tp.generate(params: store.params) }
                    BigLampButton(title: tp.nutGcode.isEmpty ? "EXPORT" : "EXPORT 2 FILES", systemImage: "square.and.arrow.up", tint: Theme.haze,
                                  lit: false, enabled: tp.toolpath != nil && !tp.isStale(for: store.params)) {
                        tp.exportGCode(params: tp.generatedParams ?? store.params)
                    }
                    BigLampButton(title: "SEND", systemImage: "paperplane", tint: Theme.haze,
                                  lit: false, enabled: tp.toolpath != nil && !tp.isStale(for: store.params)) {
                        let p = tp.generatedParams ?? store.params
                        sendToGCodeController(tp.jobFiles(params: p).map { GCodeHub.File(name: $0.name, content: $0.content) },
                                              group: ToolpathStore.fileName(p).replacingOccurrences(of: ".nc", with: ""))
                    }
                    .help("Send to SwarfGRBL at \(GCodeHub.address)")
                }
                .padding(.top, 4)
                if !tp.nutGcode.isEmpty {
                    Text("Fender nut: two files. Run the board job, change to the nut slot bit, re-probe Z, then run the nut slot job.")
                        .font(Theme.heading(10.5)).foregroundStyle(Theme.dim)
                }
            }
            .padding(14)
        }
        .gmCard()
    }
}

// MARK: - Summary

struct SummaryPanel: View {
    @EnvironmentObject var tp: ToolpathStore

    private func row(_ k: String, _ v: String, lit: Bool = false) -> some View {
        HStack(spacing: 6) {
            FieldCaption(k)
            Spacer(minLength: 4)
            Text(v).font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(lit ? Theme.amber : Theme.offwhite)
                .shadow(color: lit ? Theme.amber.opacity(0.6) : .clear, radius: 2.5)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("Job")
                if let path = tp.toolpath {
                    row("Run time", GCodeWriter.formatTime(path.totalTime), lit: true)
                    row("Cutting length", String(format: "%.1f m", path.cutLength / 1000))
                    row("Moves", "\(path.moves.count)")
                    row("G-code lines", "\(tp.gcode.split(separator: "\n").count)")
                    SectionLabel("Operations").padding(.top, 6)
                    ForEach(tp.summary) { s in
                        HStack(spacing: 8) {
                            LedDot(on: true, color: Color(nsColor: opColor(s.op)), size: 7)
                            Text(s.op.title.uppercased()).font(Theme.caption(10)).tracking(0.8)
                            Spacer()
                            Text(GCodeWriter.formatTime(s.seconds))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.offwhite)
                        }
                    }
                    SectionLabel("Sequence").padding(.top, 6)
                    Text("1  Rough the top surface in passes across the board width, extending past the edges to the blank, leaving 0.5 mm.\n2  Rough a trench round the outline, outer loop then inner loop on every layer, leaving 0.5 mm on the edge and floor, stepping over the tabs.\n3  Finish the surface at 50% overlap.\n4  Cut the outline at full depth, leaving tabs.")
                        .font(Theme.heading(10.5)).foregroundStyle(Theme.dim)
                } else {
                    Text("Generate a toolpath to see the job summary.")
                        .font(Theme.heading(10.5)).foregroundStyle(Theme.dim)
                }
            }
            .padding(14)
        }
        .gmCard()
    }
}

// MARK: - Playback bar

struct PlaybackBar: View {
    @EnvironmentObject var tp: ToolpathStore
    let enabled: Bool
    @ObservedObject var playback: Playback
    @Binding var preset: ViewPreset
    @Binding var presetToken: Int
    @Binding var showRapids: Bool
    @Binding var showBoard: Bool

    var body: some View {
        HStack(spacing: 12) {
            BigLampButton(title: playback.isPlaying ? "PAUSE" : "PLAY",
                          systemImage: playback.isPlaying ? "pause.fill" : "play.fill",
                          enabled: enabled) { playback.toggle() }
            LatchButton(title: "RESTART", on: false) { playback.time = 0 }.frame(width: 70).disabled(!enabled)
            HStack(spacing: 4) {
                ForEach([1.0, 10.0, 50.0, 200.0, 1000.0], id: \.self) { sp in
                    LatchButton(title: "\(Int(sp))×", on: playback.speed == sp, tint: Theme.haze) { playback.speed = sp }
                        .frame(width: 48)
                }
            }
            LevelSlider(value: Binding(get: { playback.time }, set: { playback.time = $0 }),
                        range: 0...max(playback.total, 0.001))
                .frame(minWidth: 160)
            Text("\(GCodeWriter.formatTime(playback.time)) / \(GCodeWriter.formatTime(playback.total))")
                .font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.amber)
                .frame(width: 150, alignment: .trailing)
            Rectangle().fill(Theme.gold.opacity(0.25)).frame(width: 1, height: 20)
            HStack(spacing: 4) {
                ForEach([ViewPreset.iso, .top, .side]) { p in
                    LatchButton(title: p.title.uppercased(), on: p == preset) { preset = p; presetToken += 1 }.frame(width: 50)
                }
                LatchButton(title: "RAPIDS", on: showRapids, tint: Theme.steel) { showRapids.toggle() }.frame(width: 60)
                LatchButton(title: "BOARD", on: showBoard, tint: Theme.steel) { showBoard.toggle() }.frame(width: 60)
                if !tp.nutGcode.isEmpty {
                    LatchButton(title: "NUT SLOT", on: tp.showNutSlot, tint: Color(nsColor: ModelViewer.Coordinator.slotColor)) { tp.showNutSlot.toggle() }.frame(width: 84)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(Theme.obsidian.opacity(0.88))
        .overlay(alignment: .top) { Rectangle().fill(Theme.gold.opacity(0.4)).frame(height: 1) }
    }
}

/// Shows its content at natural size, scaling it down (never up) so the whole thing is visible in the available height.
struct FitToHeight<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @State private var natural: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let scale = natural.height > 0 ? min(1, geo.size.height / natural.height, geo.size.width / max(natural.width, 1)) : 1
            content()
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: geo.size.width / scale, alignment: .topLeading)
                .background(GeometryReader { g in
                    Color.clear.onAppear { natural = CGSize(width: geo.size.width, height: g.size.height) }
                        .onChange(of: g.size.height) { natural = CGSize(width: geo.size.width, height: $0) }
                })
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }
}
