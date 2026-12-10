import SwiftUI

struct SettingsView: View {
    let monitor: RunMonitor
    let updates: UpdateController

    @State private var repos: [RepoSummary] = []
    @State private var loading = true
    @State private var query = ""
    @State private var loginDraft = ""
    @State private var openAtLogin = true
    @State private var repoListHeight: CGFloat = 0
    @FocusState private var focus: Field?

    private enum Field {
        case search, login
    }

    private var settings: AppSettings { monitor.settings }
    private var update: UpdateModel { updates.model }
    private var watched: Set<String> { Set(settings.watchedRepos) }
    private var actorFilter: ActorFilter { settings.actorFilter }

    var body: some View {
        VStack(spacing: 0) {
            if let account = monitor.account {
                section { accountSection(account) }
                divider
            }

            section { triggeredBy }
            divider
            section { repositories }
            divider
            section { appearance }
            divider
            section { startup }
            divider
            section { version }
        }
        .padding(EdgeInsets(top: 4, leading: 14, bottom: 16, trailing: 14))
        .onAppear { openAtLogin = settings.openAtLogin }
        .task {
            repos = await monitor.listRepos()
            loading = false
        }
    }

    // MARK: - Layout helpers

    private func section<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
    }

    private var divider: some View {
        Rectangle().fill(Theme.divider).frame(height: 1)
    }

    private func heading(_ title: String, count: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.66)
                .foregroundStyle(Theme.muted)
            Spacer()
            if let count {
                Text(count)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.dim)
            }
        }
        .padding(.bottom, 8)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .lineSpacing(3)
            .foregroundStyle(Theme.dim)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)
    }

    // MARK: - Account

    private func accountSection(_ account: Account) -> some View {
        HStack(spacing: 10) {
            AsyncImage(url: URL(string: account.avatarUrl)) { image in
                image.resizable()
            } placeholder: {
                Circle().fill(Theme.border)
            }
            .frame(width: 30, height: 30)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 0) {
                Text(account.login)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.bright)
                Text(scopeLabel(account))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.muted)
            }

            Spacer()

            Button("Sign out") {
                monitor.signOut()
            }
            .buttonStyle(GhostButtonStyle())
        }
    }

    private func scopeLabel(_ account: Account) -> String {
        if account.scopes.isEmpty {
            return "fine-grained token"
        }
        let missing = ["repo", "workflow"].filter { !account.scopes.contains($0) }
        return missing.isEmpty ? "repo, workflow" : "missing scope: \(missing.joined(separator: ", "))"
    }

    // MARK: - Triggered by

    private var triggeredBy: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Triggered by")

            HStack(spacing: 3) {
                segment("Anyone", .all)
                segment("Only me", .me)
                segment("Specific people", .only)
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 9).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))

            if actorFilter.mode == .only {
                VStack(alignment: .leading, spacing: 6) {
                    if actorFilter.logins.isEmpty {
                        Text("No one yet — nothing will show up.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.dim)
                    } else {
                        FlowLayout(spacing: 4) {
                            ForEach(actorFilter.logins, id: \.self) { login in
                                chip(login)
                            }
                        }
                    }

                    TextField("GitHub username, then Enter", text: $loginDraft)
                        .focused($focus, equals: .login)
                        .modifier(FieldChrome(focused: focus == .login))
                        .onSubmit(addLogin)
                }
                .padding(.top, 8)
            }

            note(actorNote)
        }
    }

    private func segment(_ label: String, _ mode: ActorMode) -> some View {
        let on = actorFilter.mode == mode
        return Button(label) {
            monitor.setActorFilter(ActorFilter(mode: mode, logins: actorFilter.logins))
        }
        .buttonStyle(SegmentStyle(on: on))
    }

    private func chip(_ login: String) -> some View {
        HStack(spacing: 4) {
            Text(login)
            Button {
                monitor.setActorFilter(ActorFilter(mode: actorFilter.mode, logins: actorFilter.logins.filter { $0 != login }))
            } label: {
                Text("×")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted2)
                    .padding(.horizontal, 2)
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
        .font(.system(size: 10.5))
        .foregroundStyle(Theme.text)
        .padding(EdgeInsets(top: 2, leading: 7, bottom: 2, trailing: 4))
        .background(Capsule().fill(Theme.border))
    }

    private func addLogin() {
        var value = loginDraft.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("@") {
            value.removeFirst()
        }
        if !value.isEmpty, !actorFilter.logins.contains(value) {
            monitor.setActorFilter(ActorFilter(mode: actorFilter.mode, logins: actorFilter.logins + [value]))
        }
        loginDraft = ""
    }

    private var actorNote: String {
        switch actorFilter.mode {
        case .all: "Every run in the repositories below shows up."
        case .me: "Only runs triggered by \(monitor.myLogin ?? "you")."
        case .only: "Only runs triggered by the people listed above."
        }
    }

    // MARK: - Repositories

    private var repositories: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Repositories", count: watched.isEmpty ? "auto" : "\(watched.count) watched")

            HStack(spacing: 6) {
                TextField("Search repositories", text: $query)
                    .focused($focus, equals: .search)
                    .modifier(FieldChrome(focused: focus == .search))

                if !watched.isEmpty {
                    Button("Reset") {
                        monitor.setWatchedRepos([])
                    }
                    .buttonStyle(GhostButtonStyle(small: true))
                }
            }
            .padding(.bottom, 8)

            if watched.isEmpty {
                note("Watching your \(AppSettings.autoRepoCount) most recently updated repositories. Tick any below to choose yourself.")
                    .padding(.top, 0)
                    .padding(.bottom, 8)
            }

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(filteredRepos) { repo in
                        RepoRow(repo: repo, checked: watched.contains(repo.fullName)) {
                            toggleRepo(repo.fullName)
                        }
                    }

                    if loading {
                        note("Loading repositories…")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                    } else if filteredRepos.isEmpty {
                        note("Nothing matches “\(query)”.")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                    }
                }
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: RepoListHeightKey.self, value: proxy.size.height)
                })
            }
            .onPreferenceChange(RepoListHeightKey.self) { height in
                Task { @MainActor in repoListHeight = height }
            }
            .frame(height: min(260, repoListHeight))
            .padding(.horizontal, -6)
        }
    }

    private var filteredRepos: [RepoSummary] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = needle.isEmpty ? repos : repos.filter { $0.fullName.lowercased().contains(needle) }

        // Watched repos float to the top so a long list stays manageable.
        return list.sorted { a, b in
            let aOn = watched.contains(a.fullName)
            let bOn = watched.contains(b.fullName)
            return aOn && !bOn
        }
    }

    private func toggleRepo(_ fullName: String) {
        var next = watched
        if next.contains(fullName) {
            next.remove(fullName)
        } else {
            next.insert(fullName)
        }
        // Keep the user's order so the list does not reshuffle under them.
        let ordered = settings.watchedRepos.filter { next.contains($0) } + (next.contains(fullName) && !settings.watchedRepos.contains(fullName) ? [fullName] : [])
        monitor.setWatchedRepos(ordered)
    }

    // MARK: - Appearance

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Cards")

            HStack(spacing: 8) {
                ForEach(CardTheme.allCases, id: \.self) { theme in
                    ThemeTile(theme: theme, selected: settings.cardTheme == theme) {
                        settings.setCardTheme(theme)
                    }
                }
            }

            note(settings.cardTheme.note)

            HStack(spacing: 10) {
                Text("Show the latest commit message")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                Spacer()
                SwitchView(on: settings.showCommitMessage)
            }
            .padding(.top, 14)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeOut(duration: 0.15)) {
                    settings.setShowCommitMessage(!settings.showCommitMessage)
                }
            }

            note(settings.showCommitMessage
                ? "Each card shows the subject line of the commit it is building, so you can see what is deploying."
                : "Cards show only the workflow and branch.")

            HStack(spacing: 10) {
                Text("Show cards only when I click the menu bar icon")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                Spacer()
                SwitchView(on: settings.cardsOnClick)
            }
            .padding(.top, 14)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeOut(duration: 0.15)) {
                    settings.setCardsOnClick(!settings.cardsOnClick)
                }
            }

            note(settings.cardsOnClick
                ? "The cards stay out of sight until you click the crown; click it again to put them away. The crown counts the runs that are going."
                : "Cards slide in the moment a run starts or another app has something to show.")

            HStack(spacing: 10) {
                Text("Show cards from other apps")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                Spacer()
                SwitchView(on: settings.showExternalCards)
            }
            .padding(.top, 14)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeOut(duration: 0.15)) {
                    settings.setShowExternalCards(!settings.showExternalCards)
                }
            }

            note(settings.showExternalCards
                ? "Apps like KingMail add their cards to the stack through cards.sock."
                : "Only runs. Other apps cannot reach the stack.")

            HStack(spacing: 10) {
                Text("Share run status with other apps")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                Spacer()
                SwitchView(on: settings.shareRunStatus)
            }
            .padding(.top, 14)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeOut(duration: 0.15)) {
                    settings.setShareRunStatus(!settings.shareRunStatus)
                }
            }

            note(settings.shareRunStatus
                ? "Other apps can read what is running and how it ended from runs.json."
                : "Your runs stay in KingProgress. Other apps cannot see them.")

            HStack(spacing: 10) {
                Text("Corner of the screen")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                Spacer()
                HStack(spacing: 3) {
                    ForEach(StackCorner.allCases, id: \.self) { corner in
                        Button(corner.label) {
                            settings.setStackCorner(corner)
                        }
                        .buttonStyle(SegmentStyle(on: settings.stackCorner == corner))
                    }
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 9).fill(Theme.panel))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.border))
                .frame(width: 200)
            }
            .padding(.top, 14)

            note(settings.stackCorner.isTop
                ? "Under the menu bar, with the newest card on top."
                : "Above the Dock, out of the way of notifications. The newest card is still on top.")

            HStack(spacing: 10) {
                Text("Position on screen")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                Spacer()
                Button("Back to the \(settings.stackCorner.label.lowercased())") {
                    settings.setPopupOffset(.zero)
                }
                .buttonStyle(GhostButtonStyle(small: true))
                .disabled(settings.popupOffset == .zero)
                .opacity(settings.popupOffset == .zero ? 0.5 : 1)
            }
            .padding(.top, 14)

            note("Drag any card to move the whole stack out of the way. It stays where you leave it.")
        }
    }

    // MARK: - Startup

    private var startup: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Startup")

            HStack(spacing: 10) {
                Text("Open KingProgress when I log in")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                Spacer()
                SwitchView(on: openAtLogin)
            }
            .contentShape(Rectangle())
            .onTapGesture { setOpenAtLogin(!openAtLogin) }

            note(openAtLogin
                ? "KingProgress comes back in the menu bar after a restart, without a window in the way."
                : "You start KingProgress yourself. Runs you miss while it is closed stay missed.")
        }
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        // Optimistic, so the switch moves under the finger; put it back if
        // the OS refused the change.
        withAnimation(.easeOut(duration: 0.15)) { openAtLogin = enabled }
        settings.setOpenAtLogin(enabled)

        guard LaunchAtLogin.isInstalled else {
            return
        }

        do {
            try LaunchAtLogin.set(enabled)
        } catch {
            withAnimation(.easeOut(duration: 0.15)) { openAtLogin = !enabled }
            settings.setOpenAtLogin(!enabled)
        }
    }

    // MARK: - Version

    private var version: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Version", count: update.currentVersion)

            HStack(spacing: 10) {
                Text(updateLine)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)

                Spacer()

                if update.status == .ready {
                    Button("Restart now") {
                        updates.installUpdate()
                    }
                    .buttonStyle(GhostButtonStyle(small: true))
                } else {
                    Button("Check now") {
                        updates.checkNow()
                    }
                    .buttonStyle(GhostButtonStyle(small: true))
                    .disabled(update.status == .checking || !updates.canCheck)
                    .opacity(update.status == .checking || !updates.canCheck ? 0.5 : 1)
                }
            }

            if update.status == .downloading {
                IndeterminateBar()
                    .padding(.top, 8)
            }

            note(updateNote)
        }
    }

    private var updateLine: String {
        switch update.status {
        case .checking: "Checking for a newer version…"
        case .downloading: "Downloading \(update.newVersion ?? "the update")…"
        case .ready: "KingProgress \(update.newVersion ?? "") is ready to install."
        case .error: "Could not check for updates."
        case .idle: "KingProgress is up to date."
        }
    }

    private var updateNote: String {
        switch update.status {
        case .ready:
            return "It installs on the next restart, whether you do it now or quit later."
        case .error:
            return "\(update.message ?? "KingProgress could not reach GitHub.") It tries again in a few hours."
        case .idle where update.checkedAt != nil:
            let time = update.checkedAt!.formatted(date: .omitted, time: .shortened)
            return "Checked at \(time). KingProgress checks a few times a day and installs new versions on restart."
        default:
            return "KingProgress checks GitHub a few times a day and installs new versions on restart."
        }
    }
}

// MARK: - Pieces

private struct RepoListHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct SegmentStyle: ButtonStyle {
    let on: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .foregroundStyle(on ? Theme.bright : Theme.muted2)
            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Theme.raised : .clear))
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.15), value: on)
    }
}

private struct RepoRow: View {
    let repo: RepoSummary
    let checked: Bool
    let toggle: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { checked }, set: { _ in toggle() }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .controlSize(.small)

            Text(repo.fullName)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)

            if repo.isPrivate {
                tag("private")
            } else if repo.isFork {
                tag("fork")
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.panel : .clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .onHover { hovering = $0 }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5))
            .foregroundStyle(Theme.muted)
            .padding(.vertical, 1)
            .padding(.horizontal, 5)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.border))
    }
}

/// A miniature card in one of the two looks, as a button. The glass one
/// sits on a bit of colour so the see-through effect is visible without
/// waiting for a run.
private struct ThemeTile: View {
    let theme: CardTheme
    let selected: Bool
    let select: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            VStack(spacing: 6) {
                ZStack {
                    backdrop
                    miniCard
                        .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
                }
                .frame(height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                Text(theme.label)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.bright : Theme.muted2)
            }
            .padding(5)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 11).fill(hovering && !selected ? Theme.panel : .clear))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(selected ? Theme.blue : Theme.border2, lineWidth: selected ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 11))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.15), value: selected)
    }

    @ViewBuilder
    private var backdrop: some View {
        switch theme {
        case .classic:
            Theme.bg
        case .glass:
            LinearGradient(
                colors: [Color(hex: 0x5b3fd6), Color(hex: 0x1f6fe0), Color(hex: 0x1fb08a)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private static let miniShape = RoundedRectangle(cornerRadius: 7, style: .continuous)

    private var miniCard: some View {
        let accent = ActionState.success.accent
        return surfaced(
            HStack(spacing: 7) {
                Circle().fill(accent).frame(width: 5, height: 5)
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(Color.white.opacity(0.7)).frame(width: 46, height: 4)
                    Capsule().fill(Color.white.opacity(0.35)).frame(width: 30, height: 3)
                }
                Spacer(minLength: 0)
                Capsule().fill(accent.opacity(0.6)).frame(width: 18, height: 6)
            }
            .padding(EdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 10))
            .overlay(alignment: .leading) { Rectangle().fill(accent).frame(width: 2) }
            .clipShape(Self.miniShape)
        )
    }

    // Drawn rather than real glass: a thumbnail this small only needs to
    // hint at the look, and drawn it also shows up in the README snapshots,
    // which cannot capture the system's material.
    private func surfaced(_ content: some View) -> some View {
        content
            .background(miniSurface)
            .clipShape(Self.miniShape)
            .overlay(Self.miniShape.strokeBorder(Color.white.opacity(theme == .glass ? 0.4 : 0.1), lineWidth: 1))
            .shadow(color: .black.opacity(theme == .glass ? 0.25 : 0.5), radius: 4, y: 3)
    }

    @ViewBuilder
    private var miniSurface: some View {
        switch theme {
        case .classic:
            LinearGradient(colors: [Color(hex: 0x202731), Color(hex: 0x131820)], startPoint: .top, endPoint: .bottom)
        case .glass:
            ZStack {
                Color.black.opacity(0.28)
                Color.white.opacity(0.16)
            }
        }
    }
}

private struct SwitchView: View {
    let on: Bool

    var body: some View {
        HStack {
            if on { Spacer(minLength: 0) }
            Circle()
                .fill(on ? Color.white : Theme.muted2)
                .frame(width: 11, height: 11)
            if !on { Spacer(minLength: 0) }
        }
        .padding(2)
        .frame(width: 30, height: 17)
        .background(Capsule().fill(on ? Theme.blueStrong : Theme.border))
        .overlay(Capsule().strokeBorder(on ? Theme.blueStrong : Theme.border2))
    }
}

private struct IndeterminateBar: View {
    var body: some View {
        MotionBar(motion: .sweep, colors: [Theme.blueStrong], track: Theme.border)
            .frame(height: 3)
    }
}

/// Lays chips out left to right, wrapping onto the next line.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(width: width == .infinity ? x : width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
