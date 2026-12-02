import AppKit
import SwiftUI
import WithPinCore

private func adaptiveColor(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
        let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255, alpha: 1)
    })
}

private let paper = adaptiveColor(light: (248, 247, 239), dark: (41, 43, 37))
private let surface = adaptiveColor(light: (252, 251, 246), dark: (50, 53, 46))
private let sidebar = adaptiveColor(light: (241, 238, 228), dark: (56, 58, 48))
private let hoverBg = adaptiveColor(light: (238, 234, 223), dark: (65, 68, 58))
private let ink = adaptiveColor(light: (40, 44, 39), dark: (248, 247, 239))
private let mutedInk = adaptiveColor(light: (101, 98, 86), dark: (195, 191, 176))
private let faintInk = adaptiveColor(light: (138, 134, 120), dark: (154, 150, 136))
private let line = adaptiveColor(light: (228, 224, 212), dark: (69, 72, 61))
private let lineStrong = adaptiveColor(light: (206, 199, 183), dark: (98, 100, 84))
private let accentInk = adaptiveColor(light: (54, 90, 66), dark: (166, 200, 173))
private let accentSoft = adaptiveColor(light: (227, 234, 220), dark: (55, 77, 60))
private let accentText = adaptiveColor(light: (43, 74, 53), dark: (197, 228, 199))
private let dangerInk = adaptiveColor(light: (155, 70, 51), dark: (255, 173, 152))
private let dangerSoft = adaptiveColor(light: (244, 228, 220), dark: (83, 54, 46))
private let warnInk = adaptiveColor(light: (138, 106, 31), dark: (241, 216, 146))
private let warnSoft = adaptiveColor(light: (243, 234, 210), dark: (82, 69, 35))
private let chipOnFg = adaptiveColor(light: (252, 251, 246), dark: (37, 43, 34))
private let toastBg = adaptiveColor(light: (31, 35, 30), dark: (21, 25, 16))
private let toastText = adaptiveColor(light: (248, 247, 239), dark: (248, 247, 239))
private let toastLink = adaptiveColor(light: (185, 211, 176), dark: (185, 211, 176))

private extension View {
    @ViewBuilder func noFocusRing() -> some View {
        if #available(macOS 14.0, *) {
            self.focusEffectDisabled()
        } else {
            self
        }
    }
}

private let quickAnimation = Animation.easeOut(duration: 0.14)
private let springSnap = Animation.spring(response: 0.28, dampingFraction: 0.84)

private struct EdgeHandleShape: Shape {
    var dockedRight: Bool
    var radius: CGFloat = 13
    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.width, rect.height / 2)
        var path = Path()
        if dockedRight {
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY))
            path.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(-180), clockwise: true)
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - r))
            path.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r), radius: r, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
            path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
            path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

private enum TaskFilter: String, CaseIterable, Identifiable {
    case today = "今天"
    case week = "本周"
    case inbox = "待安排"
    case all = "全部"
    case completed = "已完成"
    var id: String { rawValue }

    func includes(_ task: PinTask, now: Date = Date()) -> Bool {
        if self == .completed { return task.completedAt != nil }
        switch self {
        case .today:
            let start = Calendar.current.startOfDay(for: now)
            let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? now
            if task.completedAt != nil {
                return [task.draft.due, task.draft.remind].contains { date in date.map { $0 >= start && $0 < end } == true }
            }
            return [task.draft.due, task.draft.remind].contains { date in date.map { $0 < end } == true }
        case .week:
            let calendar = Calendar.current
            let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
            let end = calendar.date(byAdding: .day, value: 7, to: start) ?? now
            return [task.draft.due, task.draft.remind].contains { date in date.map { $0 >= start && $0 < end } == true }
        case .inbox: return task.draft.due == nil
        case .all, .completed: return true
        }
    }
}

struct EdgeView: View {
    @ObservedObject var model: PinModel
    var open: () -> Void
    var onDrag: (CGFloat) -> Void

    @State private var hovering = false
    @State private var dragging = false
    @State private var lastDragY: CGFloat?

    var body: some View {
        let overdue = model.tasks.filter { $0.completedAt == nil && $0.draft.due.map({ $0 < Date() }) == true }.count
        let right = model.side == .right
        let shape = EdgeHandleShape(dockedRight: right)
        let width: CGFloat = hovering || dragging ? 32 : 28

        HStack(spacing: 0) {
            if right { Spacer(minLength: 0) }
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(accentInk)
                    .frame(width: 4, height: hovering ? 30 : 24)
                if overdue > 0 {
                    Text("\(overdue)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(dangerInk)
                }
            }
            .frame(width: width, height: 92)
            .background(paper, in: shape)
            .overlay(shape.stroke(hovering ? accentInk.opacity(0.6) : lineStrong, lineWidth: 1))
            .shadow(color: .black.opacity(hovering ? 0.14 : 0.07), radius: hovering ? 6 : 3, x: right ? -1 : 1, y: 1)
            .contentShape(Rectangle())
            if !right { Spacer(minLength: 0) }
        }
        .frame(width: 34, height: 100)
        .animation(springSnap, value: hovering)
        .onHover { hovering = $0 }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if abs(value.translation.height) > 4 {
                        dragging = true
                    }
                    if dragging {
                        let prev = lastDragY ?? value.startLocation.y
                        let delta = -(value.location.y - prev)
                        lastDragY = value.location.y
                        if abs(delta) > 0.5 { onDrag(delta) }
                    }
                }
                .onEnded { _ in
                    let wasDragging = dragging
                    dragging = false
                    lastDragY = nil
                    if !wasDragging { open() }
                }
        )
        .help("点击展开 WithPin · 上下拖动可调位置")
        .accessibilityLabel("展开 WithPin")
    }
}

struct PinPanel: View {
    @ObservedObject var model: PinModel
    var hide: () -> Void
    var move: () -> Void
    var chooseDisplay: () -> Void
    var openLargerNote: (PinNote) -> Void
    var registerNoteSave: ((() -> Bool)?) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabNamespace
    @State private var filter: TaskFilter = .today
    @State private var showSearch = false
    @State private var taskQuery = ""
    @State private var noteQuery = ""
    @State private var folderFilter: UUID?
    @State private var folderEditorMode: FolderEditorMode?
    @State private var folderNameInput = ""
    @State private var showTimeline = true
    @State private var showReview = false
    @State private var noteMode: NoteMode = .edit
    @State private var flushNote: (() -> Bool)?
    @State private var quickTitle = ""
    @State private var ignoreAutoParse = false
    @FocusState private var quickFocused: Bool
    @FocusState private var searchFocused: Bool

    enum NoteMode: String { case edit = "编辑", preview = "预览" }
    enum FolderEditorMode: Equatable { case create, rename(PinFolder) }

    private var parsedQuick: ParsedTaskInput {
        ignoreAutoParse ? ParsedTaskInput(title: quickTitle.trimmingCharacters(in: .whitespacesAndNewlines))
            : NaturalTimeParser.parse(quickTitle)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                if model.route == .list { header }
                if model.ready { content } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(paper)

            if let toast = model.toast {
                floatingToast(toast)
                    .padding(.horizontal, 14)
                    .padding(.bottom, model.route == .list && model.tab == .tasks ? 48 : 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(lineStrong.opacity(0.8), lineWidth: 1)
        )
        .foregroundStyle(ink)
        .tint(accentInk)
        .animation(reduceMotion ? nil : springSnap, value: model.route)
        .animation(reduceMotion ? nil : springSnap, value: model.toast?.id)
        .animation(reduceMotion ? nil : springSnap, value: showSearch)
        .onExitCommand { handleEscape() }
        .onChange(of: quickTitle) { newValue in
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ignoreAutoParse = false
            }
        }
        .background {
            // Hidden keyboard shortcut triggers for effortless keyboard navigation
            Group {
                Button("") { toggleSearch() }.keyboardShortcut("f", modifiers: .command)
                Button("") {
                    if model.route != .list { _ = navigate(.list) }
                    model.tab = .tasks
                    quickFocused = true
                }.keyboardShortcut("k", modifiers: .command)
                Button("") {
                    if navigate(.list) { withAnimation(springSnap) { model.tab = .tasks } }
                }.keyboardShortcut("1", modifiers: .command)
                Button("") {
                    if navigate(.list) { withAnimation(springSnap) { model.tab = .notes } }
                }.keyboardShortcut("2", modifiers: .command)
                Button("") { navigate(.settings) }.keyboardShortcut(",", modifiers: .command)
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        }
    }

    private func handleEscape() {
        if folderEditorMode != nil {
            folderEditorMode = nil
        } else if showSearch {
            taskQuery = ""
            noteQuery = ""
            showSearch = false
        } else if model.route != .list {
            _ = navigate(.list)
        } else {
            hide()
        }
    }

    private func toggleSearch() {
        if model.route != .list { _ = navigate(.list) }
        withAnimation(springSnap) {
            showSearch.toggle()
            if !showSearch {
                taskQuery = ""
                noteQuery = ""
            } else {
                DispatchQueue.main.async { searchFocused = true }
            }
        }
    }

    private func floatingToast(_ toast: PinToast) -> some View {
        HStack(spacing: 10) {
            if toast.isError {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(dangerInk)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(toastLink)
            }
            Text(toast.text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(toastText)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let label = toast.actionLabel, let action = toast.action {
                Button(label) {
                    model.dismissToast()
                    action()
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(toastLink)
                .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(toast.isError ? dangerInk : toastBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
    }

    private var header: some View {
        let searchActive = showSearch || !(model.tab == .tasks ? taskQuery : noteQuery).isEmpty
        return HStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(PinTab.allCases, id: \.self) { tab in
                    let active = model.tab == tab
                    Button {
                        guard navigate(.list) else { return }
                        if model.tab != tab {
                            model.haptic(.alignment)
                            withAnimation(reduceMotion ? nil : springSnap) { model.tab = tab }
                        }
                    } label: {
                        ZStack {
                            if active {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(surface)
                                    .shadow(color: .black.opacity(0.07), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "tabIndicator", in: tabNamespace)
                            }
                            Text(tab.rawValue)
                                .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? ink : mutedInk)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).noFocusRing()
                }
            }
            .padding(3)
            .background(sidebar, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HoverIconButton(system: "magnifyingglass", label: "搜索 (⌘F)", active: searchActive) {
                toggleSearch()
            }
            if model.tab == .notes {
                HoverIconButton(system: "plus", label: "新建便签 (⌘N)", active: false) {
                    navigate(.newNote)
                }
                .keyboardShortcut("n")
                .disabled(!model.ready)
            }
            HoverIconButton(system: model.pinned ? "pin.fill" : "pin", label: model.pinned ? "取消钉住" : "钉住侧栏", active: model.pinned) {
                model.haptic()
                model.pinned.toggle()
            }
            HoverIconButton(system: "gearshape", label: "设置 (⌘,)", active: false) {
                navigate(.settings)
            }
            HoverIconButton(system: "chevron.\(model.side == .right ? "right" : "left")", label: "收起侧栏 (Esc)", active: false) {
                hide()
            }
        }
        .padding(.leading, 16).padding(.trailing, 14).padding(.top, 14).padding(.bottom, 8)
    }

    @discardableResult private func navigate(_ route: PinRoute) -> Bool {
        guard flushNote?() != false else { return false }
        model.route = route
        return true
    }

    @ViewBuilder private var content: some View {
        switch model.route {
        case .list:
            if model.tab == .tasks { taskList } else { noteList }
        case .newTask(let draft):
            TaskEditor(model: model, initial: draft, task: nil, dismiss: { navigate(.list) })
        case .task(let id):
            if let task = model.task(id) {
                TaskEditor(model: model, initial: task.draft, task: task, dismiss: { navigate(.list) }).id(id)
            } else { emptyState(icon: "checkmark.circle", title: "这条待办已不存在", subtitle: "可能已被删除或不在当前备份中") }
        case .newNote:
            noteEditor(note: PinNote())
        case .note(let id):
            if let note = model.note(id) { noteEditor(note: note).id(id) }
            else { emptyState(icon: "note.text", title: "这张便签已不存在", subtitle: "可能已被删除") }
        case .settings: settings
        }
    }

    private func noteEditor(note: PinNote) -> some View {
        NoteEditor(model: model, initial: note, focused: model.route == .newNote, mode: $noteMode,
                   openLarger: openLargerNote,
                   registerSave: { save in flushNote = save; registerNoteSave(save) },
                   finish: { navigate(.list) }, revealTasks: { show() })
    }

    private var taskList: some View {
        let now = Date()
        let currentItems = filteredTasks(now: now)
        let activeCount = currentItems.filter { $0.completedAt == nil }.count
        let doneCount = currentItems.filter { $0.completedAt != nil }.count
        let totalToday = activeCount + doneCount

        return VStack(spacing: 10) {
            // Crisp heading + date + subtle progress ring
            HStack(alignment: .firstTextBaseline) {
                Text(filter.rawValue)
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.4)
                Spacer()
                HStack(spacing: 7) {
                    Text(shortDateLabel(now))
                        .font(.system(size: 12.5))
                        .foregroundStyle(mutedInk)
                    if filter == .today && totalToday > 0 {
                        MiniProgressRing(progress: Double(doneCount) / Double(totalToday))
                        Text("\(doneCount)/\(totalToday)")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(doneCount == totalToday ? accentText : mutedInk)
                    } else {
                        Text("· \(activeCount) 项待做")
                            .font(.system(size: 12.5).monospacedDigit())
                            .foregroundStyle(mutedInk)
                    }
                }
            }
            .padding(.horizontal, 18).padding(.top, 2)

            if showSearch || !taskQuery.isEmpty {
                SearchField(text: $taskQuery, placeholder: "搜索标题、备注或来源", focused: $searchFocused)
                    .padding(.horizontal, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Filter pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(TaskFilter.allCases) { item in
                        FilterChip(title: item.rawValue, selected: filter == item) {
                            withAnimation(quickAnimation) {
                                filter = item
                                showTimeline = (item == .today)
                            }
                        }
                    }
                    FilterChip(title: "时间轴", selected: filter == .today && showTimeline) {
                        withAnimation(quickAnimation) {
                            if filter == .today { showTimeline.toggle() }
                            else { filter = .today; showTimeline = true }
                        }
                    }
                }
                .padding(.horizontal, 18)
            }

            quickTask

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if filter == .today && showTimeline { timeline(now: now) }
                    else { taskRows(now: now) }
                }
                .padding(.horizontal, 14).padding(.top, 2).padding(.bottom, 16)
            }

            footerSummary
        }
    }

    private var quickTask: some View {
        let parsed = parsedQuick
        let hasParsedTime = (parsed.remind != nil || parsed.due != nil) && !parsed.title.isEmpty
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: handleQuickPlus) {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(accentInk)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .help("添加待办")
                .accessibilityLabel("添加待办")

                TextField("记一件事，试试「下午3点 开会」", text: $quickTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .focused($quickFocused)
                    .onSubmit { createQuickTask() }

                Button("设时间") {
                    let seed = parsed.title.isEmpty ? quickTitle : parsed.title
                    let due = parsed.due ?? (parsed.remind == nil ? defaultQuickDue() : nil)
                    navigate(.newTask(TaskDraft(title: seed, due: due, remind: parsed.remind)))
                }
                .buttonStyle(.plain)
                .noFocusRing()
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(accentText)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(accentSoft, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
            }
            .padding(.leading, 8).padding(.trailing, 8).frame(height: 44)

            if hasParsedTime {
                Rectangle().fill(line).frame(height: 1).padding(.horizontal, 10)
                HStack(spacing: 6) {
                    if let remind = parsed.remind {
                        MetaPill(text: "\(smartShortDateTime(remind)) 提醒", system: "bell.fill", style: .accent)
                    }
                    if let due = parsed.due {
                        MetaPill(text: "\(smartShortDateTime(due)) 截止", system: "calendar", style: .neutral)
                    }
                    Text("→ \(parsed.title)")
                        .font(.system(size: 12))
                        .foregroundStyle(mutedInk)
                        .lineLimit(1)
                    Spacer()
                    Button { ignoreAutoParse = true } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(faintInk)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).noFocusRing()
                    .help("按原文创建，不解析时间")
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(quickFocused ? accentInk : lineStrong, lineWidth: quickFocused ? 1.3 : 1)
        )
        .shadow(color: quickFocused ? accentInk.opacity(0.08) : .clear, radius: 6, y: 2)
        .padding(.horizontal, 14)
        .animation(reduceMotion ? nil : quickAnimation, value: hasParsedTime)
        .animation(reduceMotion ? nil : quickAnimation, value: quickFocused)
    }

    private func handleQuickPlus() {
        let title = quickTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            createQuickTask()
        } else if !quickFocused {
            quickFocused = true
        } else {
            model.presentToast("请先输入待办标题", isError: true)
        }
    }

    private func defaultQuickDue() -> Date? {
        let calendar = Calendar.current
        let now = Date()
        switch filter {
        case .today:
            return calendar.date(bySettingHour: 23, minute: 59, second: 0, of: now)
        case .week:
            let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
            let endDay = calendar.date(byAdding: .day, value: 6, to: start) ?? now
            return calendar.date(bySettingHour: 23, minute: 59, second: 0, of: endDay)
        case .inbox, .all, .completed:
            return nil
        }
    }

    private func createQuickTask() {
        let raw = quickTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let parsed = parsedQuick
        let finalTitle = parsed.title.isEmpty ? raw : parsed.title
        let explicitDue = parsed.due
        let explicitRemind = parsed.remind
        let finalDue = explicitDue ?? (explicitRemind == nil ? defaultQuickDue() : nil)
        let draft = TaskDraft(title: finalTitle, due: finalDue, remind: explicitRemind)

        if let created = model.save(draft, stayOnList: true) {
            quickTitle = ""
            ignoreAutoParse = false
            model.haptic()
            if filter == .completed { filter = .all }
            // If parsed date falls outside current filter (e.g. tomorrow while on Today), keep toast clear and helpful
            let toastText: String
            if let remind = explicitRemind {
                toastText = "已添加，\(smartShortDateTime(remind)) 提醒"
            } else if let due = explicitDue {
                toastText = "已添加，\(smartShortDateTime(due)) 截止"
            } else if filter == .today {
                toastText = "已添加到今天"
            } else if filter == .week {
                toastText = "已添加到本周"
            } else {
                toastText = "已添加待办"
            }
            let createdID = created.id
            model.presentToast(toastText, actionLabel: "改时间") {
                model.show(createdID)
            }
        }
    }

    @ViewBuilder private func taskRows(now: Date) -> some View {
        let all = filteredTasks(now: now)
        let overdue = all.filter { $0.completedAt == nil && ($0.draft.due.map { $0 < now } == true) }
        let active = all.filter { !overdue.contains($0) && $0.completedAt == nil }
        let done = all.filter { $0.completedAt != nil }
        if filter == .completed {
            taskGroup("最近完成", done, now: now)
        } else {
            taskGroup("逾期", overdue, now: now, danger: true)
            taskGroup(filter == .all ? "未完成" : filter.rawValue, active, now: now)
            doneSection(done, now: now)
        }
        if all.isEmpty {
            if !taskQuery.isEmpty {
                emptyState(icon: "magnifyingglass", title: "没有找到匹配的待办", subtitle: "换个关键词试试，或按 Esc 清除搜索")
            } else if filter == .today {
                emptyState(icon: "checkmark.circle", title: "今日清清爽爽", subtitle: "按回车随手记一件事，或输入「下午3点 给小王回电话」")
            } else {
                emptyState(icon: "tray", title: "这里还没有待办", subtitle: "在上方输入标题并按回车即可添加")
            }
        }
    }

    private func matchesTaskQuery(_ task: PinTask) -> Bool {
        let needle = taskQuery.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        return needle.isEmpty || [task.draft.title, task.draft.notes, task.draft.source?.app, task.draft.source?.excerpt]
            .compactMap { $0 }.joined(separator: "\n").localizedLowercase.contains(needle)
    }

    private func filteredTasks(now: Date) -> [PinTask] {
        model.tasks.filter { task in
            filter.includes(task, now: now) && matchesTaskQuery(task)
        }.sorted(by: PinTask.isBefore)
    }

    @ViewBuilder private func taskGroup(_ title: String?, _ tasks: [PinTask], now: Date, danger: Bool = false) -> some View {
        if !tasks.isEmpty {
            if let title {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(danger ? dangerInk : mutedInk)
                    Text("\(tasks.count)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(danger ? dangerInk.opacity(0.8) : faintInk)
                }
                .padding(.horizontal, 6).padding(.top, 10).padding(.bottom, 2)
            }
            ForEach(tasks) { task in taskRow(task, now: now, overdue: danger) }
        }
    }

    private func taskRow(_ task: PinTask, now: Date, overdue: Bool = false) -> some View {
        TaskRowView(
            task: task,
            now: now,
            overdue: overdue,
            showMoveToToday: filter == .inbox && task.completedAt == nil && task.draft.due == nil,
            onToggleComplete: { model.complete(task, allowUndo: true) },
            onOpen: { navigate(.task(task.id)) },
            onSnooze: { minutes in _ = model.snooze(task.id, minutes: minutes) },
            onMoveToToday: { model.moveToToday(task) }
        )
    }

    @ViewBuilder private func doneSection(_ done: [PinTask], now: Date) -> some View {
        if !done.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation(quickAnimation) { showReview.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showReview ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                        Text("已完成")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("\(done.count)")
                            .font(.system(size: 12).monospacedDigit())
                        if !showReview {
                            Text("· 已折叠").font(.system(size: 12)).foregroundStyle(faintInk)
                        }
                        Spacer()
                    }
                    .foregroundStyle(mutedInk)
                    .padding(.horizontal, 6).padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).noFocusRing()

                if showReview {
                    ForEach(done) { task in taskRow(task, now: now) }
                }
            }
            .padding(.top, 4)
        }
    }

    private func timeline(now: Date) -> some View {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let matching = model.tasks.filter(matchesTaskQuery)

        let priorOverdue = matching.filter { task in
            task.completedAt == nil && (task.draft.due.map { $0 < startOfToday } == true)
        }.sorted(by: PinTask.isBefore)

        let priorIDs = Set(priorOverdue.map(\.id))
        let todayTimed = matching.filter { task in
            guard task.completedAt == nil, !priorIDs.contains(task.id) else { return false }
            let primary = task.draft.due ?? task.draft.remind
            return primary.map { $0 >= startOfToday && $0 < endOfToday } == true
        }.sorted(by: PinTask.isBefore)

        // Build chronologically ordered clock slots while preserving within-slot PinTask.isBefore order.
        var slots: [(key: String, tasks: [PinTask])] = []
        for task in todayTimed {
            let slotKey = timeLabel(task.draft.due ?? task.draft.remind ?? now)
            if let index = slots.firstIndex(where: { $0.key == slotKey }) {
                slots[index].tasks.append(task)
            } else {
                slots.append((key: slotKey, tasks: [task]))
            }
        }

        let untimed = matching.filter { task in
            task.completedAt == nil && task.draft.due == nil && task.draft.remind == nil
        }.sorted(by: PinTask.isBefore)

        let doneToday = filteredTasks(now: now).filter { $0.completedAt != nil }

        return Group {
            taskGroup("逾期", priorOverdue, now: now, danger: true)
            ForEach(Array(slots.enumerated()), id: \.offset) { _, slot in
                HStack(alignment: .top, spacing: 8) {
                    Text(slot.key)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(mutedInk)
                        .frame(width: 44, alignment: .trailing)
                        .padding(.top, 11)
                    Rectangle().fill(line).frame(width: 1)
                    VStack(spacing: 4) {
                        ForEach(slot.tasks) { task in
                            let isOverdue = task.draft.due.map { $0 < now } == true
                            taskRow(task, now: now, overdue: isOverdue)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            taskGroup("未设时间", untimed, now: now)
            doneSection(doneToday, now: now)
            if priorOverdue.isEmpty && todayTimed.isEmpty && untimed.isEmpty && doneToday.isEmpty {
                if !taskQuery.isEmpty {
                    emptyState(icon: "magnifyingglass", title: "没有找到匹配的待办", subtitle: "换个关键词试试，或按 Esc 清除搜索")
                } else {
                    emptyState(icon: "checkmark.circle", title: "今日清清爽爽", subtitle: "按回车随手记一件事，或输入「下午3点 给小王回电话」")
                }
            }
        }
    }

    private var noteList: some View {
        let activeFolder = folderFilter.flatMap { id in model.folders.first(where: { $0.id == id }) }
        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        folderChip("全部便签", id: nil)
                        folderChip("未归类", id: UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
                        ForEach(model.folders) { folder in folderChip(folder.name, id: folder.id) }
                    }
                }
                Button("＋ 文件夹") {
                    folderNameInput = ""
                    folderEditorMode = .create
                }
                .buttonStyle(.plain).noFocusRing()
                .font(.system(size: 12, weight: .medium)).foregroundStyle(accentText)
                if let activeFolder {
                    Button("重命名") {
                        folderNameInput = activeFolder.name
                        folderEditorMode = .rename(activeFolder)
                    }
                    .buttonStyle(.plain).noFocusRing()
                    .font(.system(size: 12)).foregroundStyle(accentText)
                    Button("删除") {
                        folderEditorMode = nil
                        model.deleteFolder(activeFolder)
                        folderFilter = nil
                    }
                    .buttonStyle(.plain).noFocusRing()
                    .font(.system(size: 12)).foregroundStyle(dangerInk)
                }
            }
            .padding(.horizontal, 16)

            if let mode = folderEditorMode {
                HStack(spacing: 6) {
                    TextField(mode == .create ? "新文件夹名称" : "输入新名称", text: $folderNameInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .onSubmit { submitFolderEditor() }
                    Button("保存") { submitFolderEditor() }
                        .buttonStyle(.plain).noFocusRing()
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(chipOnFg)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(accentInk, in: RoundedRectangle(cornerRadius: 7))
                    Button("取消") { folderEditorMode = nil }
                        .buttonStyle(.plain).noFocusRing()
                        .font(.system(size: 12))
                        .foregroundStyle(mutedInk)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(paper, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(lineStrong, lineWidth: 1))
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(accentInk.opacity(0.6), lineWidth: 1))
                .padding(.horizontal, 14)
            }

            if showSearch || !noteQuery.isEmpty {
                SearchField(text: $noteQuery, placeholder: "搜索标题或正文", focused: $searchFocused)
                    .padding(.horizontal, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    let found = filteredNotes
                    if found.isEmpty {
                        if !noteQuery.isEmpty {
                            emptyState(icon: "magnifyingglass", title: "没有找到匹配的便签", subtitle: "换个关键词试试")
                        } else {
                            emptyState(icon: "note.text", title: "随时记下手边想法", subtitle: "点右上角 ＋ 或按 ⌘N 新建第一张便签，选中文字还能直接转成待办")
                        }
                    }
                    ForEach(found) { note in
                        NoteCardView(
                            note: note,
                            folderName: note.folderId.flatMap { id in model.folders.first(where: { $0.id == id })?.name },
                            onOpen: { navigate(.note(note.id)) },
                            onTogglePin: {
                                var value = note; value.pinned.toggle()
                                model.haptic()
                                _ = model.save(value)
                            },
                            onDelete: { model.deleteNote(note.id) }
                        )
                    }
                }.padding(.horizontal, 14).padding(.bottom, 16)
            }
        }
    }

    private func submitFolderEditor() {
        let name = folderNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let mode = folderEditorMode else { return }
        switch mode {
        case .create: _ = model.createFolder(name)
        case .rename(let folder): _ = model.renameFolder(folder, name: name)
        }
        folderEditorMode = nil
        folderNameInput = ""
    }

    private var filteredNotes: [PinNote] {
        let needle = noteQuery.trimmingCharacters(in: .whitespacesAndNewlines).localizedLowercase
        return model.notes.filter { note in
            let matchesFolder = folderFilter == nil || (folderFilter?.uuidString == "00000000-0000-0000-0000-000000000001" ? note.folderId == nil : note.folderId == folderFilter)
            let matchesQuery = needle.isEmpty || "\(note.title)\n\(note.text)".localizedLowercase.contains(needle)
            return matchesFolder && matchesQuery
        }
    }

    private func folderChip(_ title: String, id: UUID?) -> some View {
        let selected = folderFilter == id
        return Button(title) { withAnimation(quickAnimation) { folderFilter = id } }
            .buttonStyle(.plain).noFocusRing()
            .font(.system(size: 12.5, weight: selected ? .medium : .regular))
            .foregroundStyle(selected ? accentText : mutedInk)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(selected ? accentSoft : .clear, in: Capsule())
            .contentShape(Capsule())
            .contextMenu {
                if let id, let folder = model.folders.first(where: { $0.id == id }) {
                    Button("重命名") { folderNameInput = folder.name; folderEditorMode = .rename(folder) }
                    Button("删除", role: .destructive) { model.deleteFolder(folder); if folderFilter == id { folderFilter = nil } }
                }
            }
    }

    private var footerSummary: some View {
        let weekCount = model.tasks.filter { $0.completedAt == nil && TaskFilter.week.includes($0) }.count
        return HStack {
            Button("Esc 收起") { hide() }
                .buttonStyle(.plain).noFocusRing()
                .font(.system(size: 12.5))
                .foregroundStyle(faintInk)
            Spacer()
            Text("本周还有 \(weekCount) 项")
                .font(.system(size: 12.5).monospacedDigit())
                .foregroundStyle(mutedInk)
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .overlay(alignment: .top) { Rectangle().fill(line).frame(height: 1) }
    }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    Text("设置")
                        .font(.system(size: 24, weight: .bold))
                        .tracking(-0.4)
                        .foregroundStyle(ink)
                    Spacer()
                    Button { navigate(.list) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                            Text("返回\(model.tab.rawValue)")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(accentText)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).noFocusRing()
                }
                .padding(.bottom, 2)

                settingsCard("侧栏") {
                    HStack {
                        Text("屏幕位置").font(.system(size: 14)).foregroundStyle(ink)
                        Spacer()
                        HStack(spacing: 2) {
                            ForEach([PinSide.left, PinSide.right], id: \.self) { side in
                                Button(side == .left ? "左侧" : "右侧") {
                                    guard model.side != side else { return }
                                    model.haptic()
                                    model.side = side
                                    move()
                                }
                                .buttonStyle(.plain).noFocusRing()
                                .font(.system(size: 12, weight: model.side == side ? .semibold : .regular))
                                .foregroundStyle(model.side == side ? ink : mutedInk)
                                .padding(.horizontal, 12).padding(.vertical, 5)
                                .background(model.side == side ? surface : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .shadow(color: model.side == side ? .black.opacity(0.06) : .clear, radius: 1, y: 1)
                            }
                        }
                        .padding(3)
                        .background(sidebar, in: RoundedRectangle(cornerRadius: 9))
                    }
                    Rectangle().fill(line).frame(height: 1)
                    Toggle(isOn: $model.pinned) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("保持侧栏展开").font(.system(size: 14)).foregroundStyle(ink)
                            Text("切到其他应用时不自动收起").font(.system(size: 12)).foregroundStyle(mutedInk)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    if NSScreen.screens.count > 1 {
                        Rectangle().fill(line).frame(height: 1)
                        HStack {
                            Text("所在显示器").font(.system(size: 14)).foregroundStyle(ink)
                            Spacer()
                            Menu {
                                ForEach(Array(NSScreen.screens.enumerated()), id: \.offset) { _, screen in
                                    Button(screen.localizedName) {
                                        UserDefaults.standard.set(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")], forKey: "display")
                                        move()
                                    }
                                }
                            } label: {
                                Text("切换显示器")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(accentText)
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(accentSoft, in: RoundedRectangle(cornerRadius: 7))
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                    }
                }

                settingsCard("WithType 联动") {
                    Toggle(isOn: Binding(get: { model.linked }, set: { model.setLink($0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("允许本机 WithType 创建待办").font(.system(size: 14)).foregroundStyle(ink)
                            Text("开启后，在 WithType 服务设置里连接 WithPin。待办只在确认后写入。")
                                .font(.system(size: 12))
                                .foregroundStyle(mutedInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                settingsCard("存储与备份") {
                    Text(model.backupLabel)
                        .font(.system(size: 12))
                        .foregroundStyle(mutedInk)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        settingsButton("导出备份") { model.exportBackup() }
                        settingsButton("恢复备份") { model.restoreBackup() }
                    }
                    settingsButton("打开本机备份目录", fullWidth: true) { model.revealBackups() }
                }

                settingsCard("通知") {
                    Text("提醒会在收起面板后继续工作。系统通知权限和勿扰模式会影响提醒送达。")
                        .font(.system(size: 12))
                        .foregroundStyle(mutedInk)
                        .fixedSize(horizontal: false, vertical: true)
                    settingsButton("打开系统通知设置", fullWidth: true) { openNotificationSettings() }
                }

                settingsCard("键盘快捷键") {
                    VStack(spacing: 6) {
                        shortcutRow("快速添加待办", "⌘K")
                        shortcutRow("搜索待办 / 便签", "⌘F")
                        shortcutRow("切换待办 / 便签", "⌘1 / ⌘2")
                        shortcutRow("收起侧栏 / 返回", "Esc")
                    }
                }

                Button { NSApp.terminate(nil) } label: {
                    Text("退出 WithPin")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(dangerInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(surface, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(line, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).noFocusRing()
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 16)
        }
    }

    private func shortcutRow(_ label: String, _ keys: String) -> some View {
        HStack {
            Text(label).font(.system(size: 12.5)).foregroundStyle(mutedInk)
            Spacer()
            Text(keys)
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .foregroundStyle(ink)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(sidebar, in: RoundedRectangle(cornerRadius: 5))
        }
    }

    private func settingsCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(mutedInk)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(line, lineWidth: 1))
    }

    private func settingsButton(_ title: String, fullWidth: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(ink)
                .frame(maxWidth: fullWidth ? .infinity : nil)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(paper, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(lineStrong, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).noFocusRing()
    }

    private func show() { model.tab = .tasks; model.route = .list }
}

private struct MiniProgressRing: View {
    var progress: Double
    var body: some View {
        ZStack {
            Circle().stroke(lineStrong.opacity(0.6), lineWidth: 2)
            Circle()
                .trim(from: 0, to: min(1, max(0, progress)))
                .stroke(accentInk, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 14, height: 14)
        .animation(springSnap, value: progress)
    }
}

private struct HoverIconButton: View {
    var system: String
    var label: String
    var active: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(active ? accentInk : (hovering ? ink : mutedInk))
                .frame(width: 30, height: 30)
                .background(active ? accentSoft : (hovering ? hoverBg : .clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).noFocusRing()
        .onHover { hovering = $0 }
        .animation(quickAnimation, value: hovering)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct FilterChip: View {
    var title: String
    var selected: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? chipOnFg : (hovering ? ink : mutedInk))
                .padding(.horizontal, 11).padding(.vertical, 4.5)
                .background(selected ? ink : (hovering ? hoverBg : .clear), in: Capsule())
                .overlay(Capsule().stroke(selected ? ink : line, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).noFocusRing()
        .onHover { hovering = $0 }
        .animation(quickAnimation, value: hovering)
    }
}

private struct TaskRowView: View {
    var task: PinTask
    var now: Date
    var overdue: Bool
    var showMoveToToday: Bool
    var onToggleComplete: () -> Void
    var onOpen: () -> Void
    var onSnooze: (Int) -> Void
    var onMoveToToday: () -> Void

    @State private var hovering = false
    @State private var optimisticDone = false

    private var visuallyDone: Bool { task.completedAt != nil || optimisticDone }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button {
                if task.completedAt == nil && !optimisticDone {
                    withAnimation(springSnap) { optimisticDone = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
                        onToggleComplete()
                        optimisticDone = false
                    }
                } else {
                    withAnimation(quickAnimation) { onToggleComplete() }
                }
            } label: {
                ZStack {
                    Circle()
                        .stroke(visuallyDone ? accentInk : (hovering ? accentInk : lineStrong), lineWidth: 1.6)
                        .frame(width: 18, height: 18)
                    if visuallyDone {
                        Circle().fill(accentInk).frame(width: 18, height: 18)
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(chipOnFg)
                    }
                }
                .scaleEffect(optimisticDone ? 1.12 : 1)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).noFocusRing()
            .accessibilityLabel(visuallyDone ? "重新打开\(task.draft.title)" : "完成\(task.draft.title)")

            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.draft.title)
                        .font(.system(size: 14.5, weight: visuallyDone ? .regular : .medium))
                        .foregroundStyle(visuallyDone ? faintInk : ink)
                        .lineLimit(2)
                        .strikethrough(visuallyDone, color: faintInk)
                    if task.draft.due != nil || (task.draft.remind != nil && !visuallyDone) || task.draft.source != nil {
                        HStack(spacing: 6) {
                            if let due = task.draft.due {
                                MetaPill(text: dueLabel(due, now: now, overdue: overdue), system: nil, style: overdue ? .danger : .neutral)
                            }
                            if let remind = task.draft.remind, !visuallyDone {
                                MetaPill(text: reminderLabel(remind, task: task, now: now), system: "bell", style: task.reminderState == .failed ? .warn : .accent)
                            }
                            if let source = task.draft.source {
                                Text("来自 \(source.app == "WithPin" ? "便签" : source.app)")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(faintInk)
                            }
                        }
                    }
                }
                .padding(.top, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }.buttonStyle(.plain).noFocusRing()

            if !visuallyDone && hovering {
                if task.draft.remind != nil {
                    Button("+30分") { onSnooze(30) }
                        .buttonStyle(.plain).noFocusRing()
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(accentText)
                        .padding(.horizontal, 7).padding(.vertical, 3.5)
                        .background(accentSoft, in: RoundedRectangle(cornerRadius: 6))
                        .help("推迟提醒 30 分钟")
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                } else if showMoveToToday {
                    Button("今天") { onMoveToToday() }
                        .buttonStyle(.plain).noFocusRing()
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(accentText)
                        .padding(.horizontal, 7).padding(.vertical, 3.5)
                        .background(accentSoft, in: RoundedRectangle(cornerRadius: 6))
                        .help("安排到今天")
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .background(overdue ? surface : (hovering ? surface.opacity(0.85) : .clear), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(overdue ? line : (hovering ? line.opacity(0.7) : .clear), lineWidth: 1))
        .onHover { hovering = $0 }
        .animation(quickAnimation, value: hovering)
        .contextMenu {
            if task.completedAt == nil {
                Button("完成") { onToggleComplete() }
                if task.draft.due == nil { Button("安排到今天") { onMoveToToday() } }
                if task.draft.remind != nil {
                    Button("10 分钟后") { onSnooze(10) }
                    Button("30 分钟后") { onSnooze(30) }
                    Button("1 小时后") { onSnooze(60) }
                }
            } else { Button("重新打开") { onToggleComplete() } }
            Button("打开详情") { onOpen() }
        }
    }
}

private struct NoteCardView: View {
    var note: PinNote
    var folderName: String?
    var onOpen: () -> Void
    var onTogglePin: () -> Void
    var onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if note.pinned {
                        HStack(spacing: 3) {
                            Image(systemName: "pin.fill").font(.system(size: 9))
                            Text("置顶").font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(accentText)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(accentSoft, in: RoundedRectangle(cornerRadius: 5))
                    }
                    Text(note.label)
                        .lineLimit(1)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(ink)
                    Spacer()
                    Text(relativeNoteDate(note.updatedAt))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(faintInk)
                        .opacity(hovering ? 0 : 1)
                }
                if !note.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(note.text.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.system(size: 13))
                        .foregroundStyle(mutedInk)
                        .lineSpacing(2)
                        .lineLimit(2)
                }
                if let folderName {
                    Text(folderName)
                        .font(.system(size: 11))
                        .foregroundStyle(faintInk)
                        .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).noFocusRing()
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button(action: onTogglePin) {
                    Image(systemName: note.pinned ? "pin.slash" : "pin")
                        .font(.system(size: 11))
                        .foregroundStyle(mutedInk)
                        .frame(width: 24, height: 24)
                        .background(hoverBg, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).noFocusRing()
                .help(note.pinned ? "取消置顶" : "置顶")
                .padding(.top, 9).padding(.trailing, 9)
                .transition(.opacity)
            }
        }
        .background(surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(hovering ? lineStrong : line, lineWidth: 1))
        .onHover { hovering = $0 }
        .animation(quickAnimation, value: hovering)
        .contextMenu {
            Button(note.pinned ? "取消置顶" : "置顶", action: onTogglePin)
            Button("打开", action: onOpen)
            Button("删除", role: .destructive, action: onDelete)
        }
    }
}

private struct SearchField: View {
    @Binding var text: String
    var placeholder: String
    var focused: FocusState<Bool>.Binding
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(faintInk)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .focused(focused)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(faintInk) }
                    .buttonStyle(.plain).noFocusRing().accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 12).frame(height: 36)
        .background(sidebar, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(focused.wrappedValue ? accentInk.opacity(0.6) : .clear, lineWidth: 1))
    }
}

private struct MetaPill: View {
    enum Style { case neutral, accent, danger, warn }
    var text: String
    var system: String?
    var style: Style = .neutral
    var body: some View {
        HStack(spacing: 4) {
            if let system { Image(systemName: system).font(.system(size: 10.5)) }
            Text(text)
        }
        .font(.system(size: 11.5, weight: style == .danger ? .semibold : .regular).monospacedDigit())
        .foregroundStyle(foreground)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var foreground: Color {
        switch style {
        case .neutral: return mutedInk
        case .accent: return accentText
        case .danger: return dangerInk
        case .warn: return warnInk
        }
    }

    private var background: Color {
        switch style {
        case .neutral: return sidebar
        case .accent: return accentSoft
        case .danger: return dangerSoft
        case .warn: return warnSoft
        }
    }
}

private func emptyState(icon: String, title: String, subtitle: String) -> some View {
    VStack(spacing: 10) {
        ZStack {
            Circle().fill(sidebar).frame(width: 44, height: 44)
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(accentInk.opacity(0.85))
        }
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(ink)
        Text(subtitle)
            .font(.system(size: 12.5))
            .foregroundStyle(mutedInk)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 260)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 52)
}

private func shortDateLabel(_ date: Date) -> String {
    let calendar = Calendar.current
    let month = calendar.component(.month, from: date)
    let day = calendar.component(.day, from: date)
    let weekdays = ["日", "一", "二", "三", "四", "五", "六"]
    let wd = weekdays[max(0, min(6, calendar.component(.weekday, from: date) - 1))]
    return "\(month)月\(day)日 周\(wd)"
}

private func smartShortDateTime(_ date: Date) -> String {
    let calendar = Calendar.current
    let hm = timeLabel(date)
    if calendar.isDateInToday(date) { return "今天 \(hm)" }
    if calendar.isDateInTomorrow(date) { return "明天 \(hm)" }
    let month = calendar.component(.month, from: date)
    let day = calendar.component(.day, from: date)
    return "\(month)月\(day)日 \(hm)"
}

private func relativeNoteDate(_ date: Date) -> String {
    let interval = Date().timeIntervalSince(date)
    if interval < 60 { return "刚刚" }
    if Calendar.current.isDateInToday(date) { return timeLabel(date) }
    let calendar = Calendar.current
    return "\(calendar.component(.month, from: date))月\(calendar.component(.day, from: date))日"
}

private func icon(_ system: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: system).frame(minWidth: 20, minHeight: 22) }
        .buttonStyle(.borderless).help(label).accessibilityLabel(label)
}

private func timeLabel(_ date: Date) -> String {
    date.formatted(date: .omitted, time: .shortened)
}

private func dueLabel(_ date: Date, now: Date, overdue: Bool) -> String {
    if overdue { return "逾期 · \(timeLabel(date))" }
    if Calendar.current.isDateInToday(date) { return "\(timeLabel(date)) 截止" }
    return "\(date.formatted(date: .numeric, time: .shortened)) 截止"
}

private func reminderLabel(_ date: Date, task: PinTask, now: Date) -> String {
    if task.reminderState == .failed { return date < now ? "提醒已错过" : "提醒未设好" }
    if Calendar.current.isDateInToday(date) { return "\(timeLabel(date)) 提醒" }
    return "\(date.formatted(date: .numeric, time: .shortened)) 提醒"
}

private func openNotificationSettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
}

private struct TaskEditor: View {
    @ObservedObject var model: PinModel
    @State var initial: TaskDraft
    var task: PinTask?
    var dismiss: () -> Void
    @State private var confirmDelete = false
    @FocusState private var titleFocused: Bool

    private var canSave: Bool {
        !initial.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center) {
                    Text(task == nil ? "新待办" : "待办详情")
                        .font(.system(size: 24, weight: .bold))
                        .tracking(-0.4)
                        .foregroundStyle(ink)
                    Spacer()
                    Button(action: dismiss) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                            Text("返回列表")
                        }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(accentText)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).noFocusRing()
                }
                .padding(.bottom, 2)

                if let task {
                    let completed = task.completedAt != nil
                    Button {
                        withAnimation(quickAnimation) {
                            model.complete(task)
                            if !completed { initial.remind = nil }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: completed ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(completed ? accentInk : mutedInk)
                            Text(completed ? "已完成（点击重新打开）" : "标为已完成")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(completed ? accentText : ink)
                            Spacer()
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(completed ? accentSoft : surface, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(completed ? accentInk.opacity(0.3) : line, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).noFocusRing()
                }

                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("标题").font(.system(size: 12.5, weight: .medium)).foregroundStyle(mutedInk)
                        TextField("要做什么？", text: $initial.title)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14.5))
                            .foregroundStyle(ink)
                            .focused($titleFocused)
                            .onSubmit { save() }
                            .padding(.horizontal, 11).padding(.vertical, 9)
                            .background(surface, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(titleFocused ? accentInk : lineStrong, lineWidth: 1))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("备注").font(.system(size: 12.5, weight: .medium)).foregroundStyle(mutedInk)
                        TextField("补充细节或上下文（可选）", text: $initial.notes, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14))
                            .foregroundStyle(ink)
                            .lineLimit(3...6)
                            .padding(.horizontal, 11).padding(.vertical, 9)
                            .background(surface, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(lineStrong, lineWidth: 1))
                    }
                }

                PinDateField(label: "截止时间", value: $initial.due, shortcuts: [.today, .tomorrow, .weekend, .clear])
                PinDateField(label: "提醒时间", value: $initial.remind, shortcuts: [.in10, .in30, .in60, .clear], disabled: task?.completedAt != nil)

                if let task {
                    reminderStatus(task)
                    if task.draft.remind != nil, task.completedAt == nil {
                        HStack(spacing: 6) {
                            Text("稍后提醒").font(.system(size: 12)).foregroundStyle(mutedInk)
                            ForEach([(10, "10 分钟"), (30, "30 分钟"), (60, "1 小时")], id: \.0) { minutes, label in
                                Button(label) { _ = model.snooze(task.id, minutes: minutes) }
                                    .buttonStyle(.plain).noFocusRing()
                                    .font(.system(size: 12))
                                    .foregroundStyle(mutedInk)
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(surface, in: Capsule())
                                    .overlay(Capsule().stroke(line, lineWidth: 1))
                            }
                        }
                    }
                }

                if let source = initial.source { sourceView(source) }

                HStack(alignment: .center) {
                    if task != nil {
                        Button("删除待办") { confirmDelete = true }
                            .buttonStyle(.plain).noFocusRing()
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(dangerInk)
                            .contentShape(Rectangle())
                    }
                    Spacer()
                    Button(action: save) {
                        Text("保存待办")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(chipOnFg)
                            .padding(.horizontal, 16).padding(.vertical, 8.5)
                            .background(accentInk.opacity(canSave ? 1 : 0.45), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain).noFocusRing()
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSave)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 18).padding(.vertical, 16)
        }
        .onAppear { titleFocused = task == nil }
        .confirmationDialog("删除这条待办？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除待办", role: .destructive) { if let task { model.deleteTask(task.id) } }
        }
    }

    @ViewBuilder private func reminderStatus(_ task: PinTask) -> some View {
        if task.reminderState == .scheduled, let date = task.draft.remind, date > Date() {
            HStack(spacing: 6) {
                Image(systemName: "bell.badge.checkmark").font(.system(size: 12))
                Text("提醒已设好 · \(timeLabel(date))").font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(accentText)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(accentSoft, in: RoundedRectangle(cornerRadius: 8))
        } else if task.reminderState == .pending {
            HStack(spacing: 6) {
                Image(systemName: "bell").font(.system(size: 12))
                Text("正在安排提醒…").font(.system(size: 12))
            }
            .foregroundStyle(mutedInk)
        } else if task.reminderState == .failed {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "bell.slash").font(.system(size: 12))
                    Text(task.reminderError ?? "提醒未设好，请检查系统通知权限。").font(.system(size: 12))
                }
                .foregroundStyle(dangerInk)
                HStack(spacing: 8) {
                    Button("重试安排") { model.queueReminder(task.id, ask: true) }
                        .buttonStyle(.plain).noFocusRing()
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(ink)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(surface, in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(lineStrong, lineWidth: 1))
                    Button("通知设置") { openNotificationSettings() }
                        .buttonStyle(.plain).noFocusRing()
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(accentText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(dangerSoft, in: RoundedRectangle(cornerRadius: 10))
        } else if task.draft.remind.map({ $0 <= Date() }) == true {
            Text("提醒时间已过").font(.system(size: 12)).foregroundStyle(warnInk)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(warnSoft, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func sourceView(_ source: PinSource) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(source.app) 摘录").font(.system(size: 12, weight: .semibold)).foregroundStyle(mutedInk)
            if let excerpt = source.excerpt {
                Text(excerpt).font(.system(size: 13)).foregroundStyle(ink).textSelection(.enabled)
            }
            if let ref = source.ref, source.app == "WithType", ref.hasPrefix("withtype://history/"), let url = URL(string: ref) {
                Button("打开 WithType 原文 ↗") { NSWorkspace.shared.open(url) }
                    .buttonStyle(.plain).noFocusRing()
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(accentText)
            }
            if let ref = source.ref, source.app == "WithPin", let id = UUID(uuidString: ref), model.note(id) != nil {
                Button("回到来源便签 ↗") { model.showNote(id) }
                    .buttonStyle(.plain).noFocusRing()
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(accentText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(sidebar, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(line, lineWidth: 1))
    }

    private func save() {
        guard canSave else { return }
        if model.save(initial, editing: task?.id, stayOnList: true) != nil {
            model.haptic()
            model.presentToast("待办已保存")
            dismiss()
        }
    }
}

private struct PinDateField: View {
    enum Shortcut { case today, tomorrow, weekend, in10, in30, in60, clear }
    var label: String
    @Binding var value: Date?
    var shortcuts: [Shortcut]
    var disabled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label).font(.system(size: 12.5, weight: .medium)).foregroundStyle(mutedInk)
                Spacer()
                if value == nil {
                    Text("未设置").font(.system(size: 12)).foregroundStyle(faintInk)
                } else {
                    Button("清除") { value = nil }
                        .buttonStyle(.plain).noFocusRing()
                        .font(.system(size: 12)).foregroundStyle(mutedInk)
                        .disabled(disabled)
                }
            }

            if let current = value {
                DatePicker(label, selection: Binding(get: { current }, set: { value = $0 }), displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .disabled(disabled)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(paper, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(line, lineWidth: 1))
            }

            HStack(spacing: 6) {
                ForEach(Array(shortcuts.filter { $0 != .clear }.enumerated()), id: \.offset) { _, shortcut in
                    Button(shortcut.title) { apply(shortcut) }
                        .buttonStyle(.plain).noFocusRing()
                        .font(.system(size: 12))
                        .foregroundStyle(mutedInk)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(paper, in: Capsule())
                        .overlay(Capsule().stroke(line, lineWidth: 1))
                        .disabled(disabled)
                }
                if value == nil {
                    Button("自选时间") { value = Date(timeIntervalSinceNow: 3600) }
                        .buttonStyle(.plain).noFocusRing()
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(accentText)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(accentSoft, in: Capsule())
                        .disabled(disabled)
                }
            }
        }
        .padding(12)
        .background(surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(line, lineWidth: 1))
        .opacity(disabled ? 0.55 : 1)
    }

    private func apply(_ shortcut: Shortcut) {
        let calendar = Calendar.current
        switch shortcut {
        case .today: value = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: Date())
        case .tomorrow: value = calendar.date(byAdding: .day, value: 1, to: calendar.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date())
        case .weekend:
            let weekday = calendar.component(.weekday, from: Date())
            let days = (7 - weekday + 1) % 7
            value = calendar.date(byAdding: .day, value: days == 0 ? 7 : days, to: calendar.date(bySettingHour: 18, minute: 0, second: 0, of: Date()) ?? Date())
        case .in10: value = Date(timeIntervalSinceNow: 600)
        case .in30: value = Date(timeIntervalSinceNow: 1800)
        case .in60: value = Date(timeIntervalSinceNow: 3600)
        case .clear: value = nil
        }
    }
}

private extension PinDateField.Shortcut {
    var title: String {
        switch self { case .today: return "今天"; case .tomorrow: return "明天"; case .weekend: return "本周末"; case .in10: return "10 分钟后"; case .in30: return "30 分钟后"; case .in60: return "1 小时后"; case .clear: return "清除" }
    }
}

struct NoteEditor: View {
    @ObservedObject var model: PinModel
    @State private var draft: PinNote
    @State private var hasPersisted: Bool
    var focused: Bool
    @Binding var mode: PinPanel.NoteMode
    var openLarger: ((PinNote) -> Void)?
    var registerSave: ((() -> Bool)?) -> Void
    var finish: () -> Void
    var revealTasks: (() -> Void)? = nil

    @State private var selection = ""
    @State private var dirtyRevision = 0
    @State private var savedRevision = 0
    @State private var needsPublish = false
    @State private var isComposing = false
    @State private var pending: Task<Void, Never>?
    @State private var confirmDelete = false

    init(
        model: PinModel,
        initial: PinNote,
        focused: Bool,
        mode: Binding<PinPanel.NoteMode>,
        openLarger: ((PinNote) -> Void)?,
        registerSave: @escaping ((() -> Bool)?) -> Void,
        finish: @escaping () -> Void,
        revealTasks: (() -> Void)? = nil
    ) {
        self.model = model
        _draft = State(initialValue: initial)
        _hasPersisted = State(initialValue: model.note(initial.id) != nil)
        self.focused = focused
        _mode = mode
        self.openLarger = openLarger
        self.registerSave = registerSave
        self.finish = finish
        self.revealTasks = revealTasks
    }

    private var isDirty: Bool { dirtyRevision != savedRevision }

    private var hasActiveMarkedText: Bool {
        if isComposing { return true }
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.hasMarkedText() {
            return true
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(action: {
                    if flush(publish: true) { finish() }
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                        Text(openLarger == nil ? "关闭编辑" : "全部便签")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(mutedInk)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).noFocusRing()
                Spacer()
                HStack(spacing: 4) {
                    ForEach([PinPanel.NoteMode.edit, PinPanel.NoteMode.preview], id: \.self) { item in
                        Button(item.rawValue) {
                            if item == .preview { _ = flush(publish: true) }
                            withAnimation(quickAnimation) { mode = item }
                        }
                            .buttonStyle(.plain).noFocusRing()
                            .font(.system(size: 12, weight: mode == item ? .medium : .regular))
                            .foregroundStyle(mode == item ? chipOnFg : mutedInk)
                            .padding(.horizontal, 9).padding(.vertical, 3.5)
                            .background(mode == item ? ink : .clear, in: Capsule())
                            .overlay(Capsule().stroke(mode == item ? ink : line, lineWidth: 1))
                    }
                }
                if hasPersisted {
                    Button("删除") { confirmDelete = true }
                        .buttonStyle(.plain).noFocusRing()
                        .font(.system(size: 12.5))
                        .foregroundStyle(dangerInk)
                }
                HoverIconButton(system: draft.pinned ? "pin.fill" : "pin", label: draft.pinned ? "取消置顶" : "置顶便签", active: draft.pinned) {
                    model.haptic()
                    edit(immediatePublish: true) { $0.pinned.toggle() }
                }
                if let openLarger {
                    HoverIconButton(system: "arrow.up.left.and.arrow.down.right", label: "在大窗口编辑", active: false) {
                        if flush(publish: true) { openLarger(draft) }
                    }
                }
            }
            TextField("无标题便签", text: Binding(get: { draft.title }, set: { title in
                guard title != draft.title else { return }
                edit { $0.title = title }
            }))
                .textFieldStyle(.plain)
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.3)
            if mode == .edit {
                HStack(spacing: 8) {
                    Spacer()
                    Text("文件夹").font(.system(size: 12)).foregroundStyle(faintInk)
                    Picker("文件夹", selection: Binding(get: { draft.folderId }, set: { id in
                        guard id != draft.folderId else { return }
                        edit(immediatePublish: true) { $0.folderId = id }
                    })) {
                        Text("未归类").tag(UUID?.none)
                        ForEach(model.folders) { folder in Text(folder.name).tag(Optional(folder.id)) }
                    }.labelsHidden().frame(maxWidth: 140)
                }
                ZStack(alignment: .bottomLeading) {
                    NoteText(
                        noteID: draft.id,
                        text: Binding(get: { draft.text }, set: { text in
                            guard text != draft.text else { return }
                            edit { $0.text = text }
                        }),
                        selection: $selection,
                        focus: focused,
                        onComposingChange: { composing in
                            isComposing = composing
                            if composing {
                                pending?.cancel()
                            } else if isDirty {
                                scheduleAutosave()
                            }
                        }
                    )
                        .background(surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(line.opacity(0.8), lineWidth: 1))
                    if !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            makeTaskFromSelection()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus.circle.fill").font(.system(size: 12))
                                Text("存为待办").font(.system(size: 12.5, weight: .semibold))
                                Text("⌘↵").font(.system(size: 11)).opacity(0.65)
                            }
                            .foregroundStyle(toastText)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(toastBg, in: Capsule())
                            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                        }
                        .buttonStyle(.plain).noFocusRing()
                        .keyboardShortcut(.return, modifiers: .command)
                        .padding(10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(springSnap, value: selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                MarkdownPreview(text: draft.text)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(14).background(surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(line.opacity(0.8), lineWidth: 1))
            }
            HStack {
                Text(isDirty ? "正在保存…" : "已保存")
                    .font(.system(size: 12.5)).foregroundStyle(faintInk)
                Spacer()
                Text("\(draft.text.count) 字")
                    .font(.system(size: 12.5).monospacedDigit()).foregroundStyle(faintInk)
            }
            .padding(.top, 8)
            .overlay(alignment: .top) { Rectangle().fill(line).frame(height: 1) }
        }
        .padding(16)
        .onAppear { registerSave { flush(publish: true) } }
        .onDisappear { _ = flush(publish: true); registerSave(nil) }
        .confirmationDialog("删除这张便签？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除便签", role: .destructive) {
                pending?.cancel()
                savedRevision = dirtyRevision
                needsPublish = false
                model.deleteNote(draft.id)
                finish()
            }
        }
    }

    private func makeTaskFromSelection() {
        let excerpt = String(selection.prefix(1200))
        guard flush(publish: true) else { return }
        let parsed = NaturalTimeParser.parse(excerpt)
        let title = String((parsed.title.isEmpty ? excerpt : parsed.title).prefix(300))
        if openLarger == nil { finish() }
        model.tab = .tasks
        model.route = .newTask(TaskDraft(title: title, due: parsed.due, remind: parsed.remind, source: PinSource(app: "WithPin", ref: draft.id.uuidString, excerpt: excerpt)))
        revealTasks?()
    }

    private func edit(immediatePublish: Bool = false, _ change: (inout PinNote) -> Void) {
        change(&draft)
        dirtyRevision += 1
        if immediatePublish {
            _ = flush(publish: true)
        } else {
            scheduleAutosave()
        }
    }

    private func scheduleAutosave() {
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            if hasActiveMarkedText {
                scheduleAutosave()
                return
            }
            _ = flush(publish: false)
        }
    }

    @discardableResult private func flush(publish: Bool) -> Bool {
        pending?.cancel()
        if !isDirty {
            if publish && needsPublish {
                needsPublish = false
                model.syncNotes()
            }
            return true
        }
        let revision = dirtyRevision
        let snapshot = draft
        guard model.save(snapshot, publish: publish, runBackup: publish) else { return false }
        hasPersisted = true
        savedRevision = revision
        needsPublish = !publish
        return true
    }
}

private struct MarkdownPreview: View {
    var text: String

    private enum Block: Identifiable {
        case code(Int, String)
        case line(Int, String)
        var id: Int {
            switch self {
            case .code(let i, _), .line(let i, _): return i
            }
        }
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var inCode = false
        var codeLines: [String] = []
        var blockIndex = 0
        for raw in text.components(separatedBy: .newlines) {
            if raw.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    result.append(.code(blockIndex, codeLines.joined(separator: "\n")))
                    blockIndex += 1
                    codeLines = []
                    inCode = false
                } else {
                    inCode = true
                }
                continue
            }
            if inCode {
                codeLines.append(raw)
            } else {
                result.append(.line(blockIndex, raw))
                blockIndex += 1
            }
        }
        if inCode {
            result.append(.code(blockIndex, codeLines.joined(separator: "\n")))
        }
        return result
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocks) { block in
                    switch block {
                    case .code(_, let content):
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(content)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(10)
                        .background(sidebar, in: RoundedRectangle(cornerRadius: 8))
                    case .line(_, let line):
                        markdownLine(line)
                    }
                }
                if text.isEmpty { Text("这张便签还没有内容。").foregroundStyle(mutedInk) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func markdownLine(_ line: String) -> some View {
        if line.trimmingCharacters(in: .whitespaces).isEmpty { EmptyView() }
        else if line.hasPrefix("### ") { Text(String(line.dropFirst(4))).font(.headline) }
        else if line.hasPrefix("## ") { Text(String(line.dropFirst(3))).font(.title3.weight(.semibold)) }
        else if line.hasPrefix("# ") { Text(String(line.dropFirst(2))).font(.title2.weight(.bold)) }
        else if line.hasPrefix("> ") { Text(String(line.dropFirst(2))).foregroundStyle(mutedInk).padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(lineStrong).frame(width: 2) } }
        else if line.hasPrefix("- [ ] ") { Label(String(line.dropFirst(6)), systemImage: "square") }
        else if line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") { Label(String(line.dropFirst(6)), systemImage: "checkmark.square.fill").foregroundStyle(mutedInk) }
        else if line.hasPrefix("- ") || line.hasPrefix("* ") { Text("•  \(String(line.dropFirst(2)))") }
        else if line.hasPrefix("---") { Divider() }
        else { Text((try? AttributedString(markdown: line)) ?? AttributedString(line)).lineSpacing(4) }
    }
}

private struct NoteText: NSViewRepresentable {
    var noteID: UUID
    @Binding var text: String
    @Binding var selection: String
    var focus: Bool
    var onComposingChange: (Bool) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let editor = scroll.documentView as? NSTextView {
            editor.delegate = context.coordinator
            editor.isRichText = false
            editor.importsGraphics = false
            editor.allowsUndo = true
            editor.drawsBackground = false
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 5
            editor.defaultParagraphStyle = style
            editor.typingAttributes = [
                .font: NSFont.systemFont(ofSize: 14.5),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: style,
            ]
            editor.font = NSFont.systemFont(ofSize: 14.5)
            editor.textColor = .labelColor
            editor.selectedTextAttributes = [
                .backgroundColor: NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                        ? NSColor(red: 66/255, green: 91/255, blue: 69/255, alpha: 1)
                        : NSColor(red: 215/255, green: 228/255, blue: 207/255, alpha: 1)
                },
            ]
            editor.textContainerInset = NSSize(width: 10, height: 12)
            editor.string = text
            context.coordinator.lastNoteID = noteID
            context.coordinator.lastSyncedText = text
            if focus { DispatchQueue.main.async { editor.window?.makeFirstResponder(editor) } }
        }
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.owner = self
        guard let editor = view.documentView as? NSTextView else { return }
        if context.coordinator.lastNoteID != noteID {
            context.coordinator.lastNoteID = noteID
            context.coordinator.lastSyncedText = text
            if editor.string != text {
                editor.string = text
            }
            return
        }
        guard !context.coordinator.isUpdatingFromEditor,
              !editor.hasMarkedText(),
              text != context.coordinator.lastSyncedText,
              editor.string != text else { return }
        let priorSelection = editor.selectedRange()
        editor.string = text
        context.coordinator.lastSyncedText = text
        let length = (text as NSString).length
        let clampedLocation = min(priorSelection.location, length)
        let clampedLength = min(priorSelection.length, max(0, length - clampedLocation))
        editor.setSelectedRange(NSRange(location: clampedLocation, length: clampedLength))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: NoteText
        var lastNoteID: UUID
        var lastSyncedText: String
        var isUpdatingFromEditor = false

        init(_ owner: NoteText) {
            self.owner = owner
            self.lastNoteID = owner.noteID
            self.lastSyncedText = owner.text
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            if editor.hasMarkedText() {
                owner.onComposingChange(true)
                return
            }
            owner.onComposingChange(false)
            let current = editor.string
            guard current != lastSyncedText else { return }
            lastSyncedText = current
            isUpdatingFromEditor = true
            owner.text = current
            isUpdatingFromEditor = false
        }

        func textDidEndEditing(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            owner.onComposingChange(false)
            let current = editor.string
            if current != lastSyncedText {
                lastSyncedText = current
                isUpdatingFromEditor = true
                owner.text = current
                isUpdatingFromEditor = false
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            if editor.hasMarkedText() {
                if !owner.selection.isEmpty { owner.selection = "" }
                return
            }
            let range = editor.selectedRange()
            let next: String
            if range.length > 0, let swiftRange = Range(range, in: editor.string) {
                next = String(editor.string[swiftRange])
            } else {
                next = ""
            }
            if owner.selection != next {
                owner.selection = next
            }
        }
    }
}
