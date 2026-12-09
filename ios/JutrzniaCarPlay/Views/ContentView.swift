import SwiftUI

struct ContentView: View {
    @ObservedObject private var player = JutrzniaAudioPlayer.shared
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("feedBaseURL") private var feedBaseURL: String = JutrzniaRepository.defaultFeedBaseURL
    @AppStorage("githubToken") private var githubToken: String = ""
    @State private var showSettings = false
    @State private var showCarPlayPreview = false
    @State private var showTomorrowSheet = false
    @State private var chosenByDate: [String: String] = [:]
    @State private var tomorrowSaveStatus: String?
    @State private var isSavingTomorrow = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.05, green: 0.06, blue: 0.09).ignoresSafeArea()

                VStack(spacing: 0) {
                    if let manifest = player.manifest {
                        headerView(manifest)
                        if showCarPlayPreview, let artwork = player.currentArtworkPreview {
                            carPlayPreviewCard(artwork)
                        }
                        segmentsList(manifest)
                        playerControls
                    } else if player.isLoading {
                        Spacer()
                        ProgressView("Ładowanie Jutrzni…")
                            .tint(.amberGold)
                            .foregroundStyle(.white)
                        Spacer()
                    } else {
                        emptyStateView
                    }
                }
            }
            .navigationTitle("Jutrznia")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation { showCarPlayPreview.toggle() }
                    } label: {
                        Image(systemName: showCarPlayPreview ? "car.fill" : "car")
                            .foregroundStyle(showCarPlayPreview ? Color.amberGold : .white)
                    }
                    .accessibilityLabel("Podgląd okładki CarPlay")
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let upcoming = player.manifest?.upcomingOptions, !upcoming.isEmpty {
                        Button {
                            showTomorrowSheet = true
                        } label: {
                            Image(systemName: "calendar.badge.plus")
                                .foregroundStyle(Color.amberGold)
                        }
                        .accessibilityLabel("Kalendarz wyborów na ten miesiąc")
                    }

                    Button {
                        Task { await player.loadJutrznia(feedBaseURL: feedBaseURL) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(.white)
                    }
                    .disabled(player.isLoading)
                    .accessibilityLabel("Odśwież dzisiejszą Jutrznię")

                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .foregroundStyle(.white)
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                settingsSheet
            }
            .sheet(isPresented: $showTomorrowSheet) {
                if let upcoming = player.manifest?.upcomingOptions, !upcoming.isEmpty {
                    monthChoicesSheet(upcoming)
                } else if let opts = player.manifest?.tomorrowOptions {
                    monthChoicesSheet([opts])
                }
            }
            .onChange(of: player.didFinishPlayback) { _, finished in
                // Show tomorrow prompt ONLY if tomorrow has >1 variant AND user hasn't already chosen one
                if finished,
                   let opts = player.manifest?.tomorrowOptions,
                   opts.variants.count > 1,
                   opts.chosenCode == nil,
                   chosenByDate[opts.date] == nil {
                    showTomorrowSheet = true
                }
            }
            .task {
                if player.manifest == nil || player.manifest?.date != JutrzniaRepository.todayISOString {
                    await player.loadJutrznia(feedBaseURL: feedBaseURL)
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active && !player.isPlaying {
                    if player.manifest == nil || player.manifest?.date != JutrzniaRepository.todayISOString {
                        Task { await player.loadJutrznia(feedBaseURL: feedBaseURL) }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func headerView(_ manifest: JutrzniaManifest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(manifest.date)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color.amberGold)
            Text(manifest.title)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.04))
    }

    private func carPlayPreviewCard(_ artwork: UIImage) -> some View {
        VStack(spacing: 6) {
            Text("Podgląd okładki CarPlay (Now Playing)")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Image(uiImage: artwork)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 220)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color.amberGold.opacity(0.4), lineWidth: 1)
                )
        }
        .padding(.vertical, 10)
        .padding(.horizontal)
        .background(Color.black.opacity(0.3))
    }

    private func segmentsList(_ manifest: JutrzniaManifest) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(manifest.segments.enumerated()), id: \.element.id) { idx, seg in
                        let isActive = idx == player.currentSegmentIndex
                        VStack(alignment: .leading, spacing: 6) {
                            Text(seg.displayHeader.uppercased())
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(isActive ? Color.amberGold : .secondary)

                            if isActive {
                                let lines = seg.text
                                    .components(separatedBy: .newlines)
                                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                    .filter { !$0.isEmpty }
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(Array(lines.enumerated()), id: \.offset) { lineIdx, line in
                                        let isLineActive = lineIdx == player.currentLineIndex
                                        let isLinePast = lineIdx < player.currentLineIndex
                                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                                            if isLineActive {
                                                Text("▸")
                                                    .font(.title3.weight(.bold))
                                                    .foregroundStyle(Color.amberGold)
                                            }
                                            Text(line)
                                                .font(isLineActive ? .title3.weight(.bold) : .title3.weight(.medium))
                                                .foregroundStyle(
                                                    isLineActive ? Color.amberGold : (isLinePast ? .white.opacity(0.4) : .white.opacity(0.72))
                                                )
                                        }
                                    }
                                }
                            } else {
                                Text(seg.text)
                                    .font(.body)
                                    .foregroundStyle(.white.opacity(0.55))
                                    .lineSpacing(4)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(isActive ? Color.amberGold.opacity(0.14) : Color.white.opacity(0.03))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(isActive ? Color.amberGold.opacity(0.55) : .clear, lineWidth: 1)
                        )
                        .id(idx)
                        .onTapGesture {
                            player.jumpToSegment(index: idx)
                            if !player.isPlaying { player.play() }
                        }
                    }
                }
                .padding()
            }
            .onChange(of: player.currentSegmentIndex) { _, newIndex in
                withAnimation(.easeInOut(duration: 0.3)) {
                    proxy.scrollTo(newIndex, anchor: .center)
                }
            }
        }
    }

    private var playerControls: some View {
        VStack(spacing: 10) {
            Slider(
                value: Binding(
                    get: { player.currentTime },
                    set: { player.seek(to: $0) }
                ),
                in: 0...max(1, player.duration)
            )
            .tint(Color.amberGold)

            HStack {
                Text(formatTime(player.currentTime))
                Spacer()
                Text(formatTime(player.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack(spacing: 28) {
                Button {
                    player.cyclePlaybackRate()
                } label: {
                    Text(formatRate(player.playbackRate))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                        .foregroundStyle(Color.amberGold)
                }
                .accessibilityLabel("Tempo odtwarzania")

                Button { player.previousSegment() } label: {
                    Image(systemName: "backward.fill")
                        .font(.title2)
                }

                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(Color.amberGold)
                }

                Button { player.nextSegment() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title2)
                }

                Color.clear.frame(width: 48, height: 1)
            }
            .foregroundStyle(.white)
            .padding(.bottom, 6)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(.ultraThinMaterial)
    }

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "sun.horizon.fill")
                .font(.system(size: 54))
                .foregroundStyle(Color.amberGold)
            Text("Brak załadowanej Jutrzni")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            if let err = player.errorMessage {
                Text(err)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
            Button("Odśwież") {
                Task { await player.loadJutrznia(feedBaseURL: feedBaseURL) }
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.amberGold)
            .foregroundStyle(.black)
            Spacer()
        }
    }

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section("Odtwarzanie") {
                    Picker("Domyślne tempo", selection: $player.playbackRate) {
                        ForEach(JutrzniaAudioPlayer.availableRates, id: \.self) { rate in
                            Text(formatRate(rate)).tag(rate)
                        }
                    }
                }
                Section("Źródło dziennej Jutrzni") {
                    TextField("https://twoj-adres.github.io/jutrznia", text: $feedBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Text("Zostaw puste, aby użyć wbudowanego testowego pliku today.json + today.mp3 z zasobów aplikacji.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Wybór Jutrzni na jutro (GitHub)") {
                    SecureField("GitHub Token (opcjonalnie)", text: $githubToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Token z uprawnieniem Contents: Write na repozytorium jutrznia-carplay pozwala zapisać z aplikacji wybór wspomnienia na jutro. Bez tokenu automat wybierze domyślnie Archidiecezję Krakowską lub dzień powszedni.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Zapisz i przeładuj") {
                        showSettings = false
                        Task { await player.loadJutrznia(feedBaseURL: feedBaseURL) }
                    }
                }
            }
            .navigationTitle("Ustawienia")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Zamknij") { showSettings = false }
                }
            }
        }
    }

    private func monthChoicesSheet(_ days: [DayOptions]) -> some View {
        NavigationStack {
            List {
                if let status = tomorrowSaveStatus {
                    Section {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(Color.amberGold)
                    }
                }

                ForEach(days) { day in
                    let activeCode = chosenByDate[day.date]
                        ?? day.chosenCode
                        ?? day.variants.first(where: \.isDefault)?.code

                    Section {
                        ForEach(day.variants) { variant in
                            Button {
                                chosenByDate[day.date] = variant.code
                                Task { await saveTomorrowChoice(date: day.date, code: variant.code) }
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: activeCode == variant.code ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(Color.amberGold)
                                        .padding(.top, 2)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(variant.label)
                                            .foregroundStyle(.white)
                                            .font(.subheadline)
                                        HStack(spacing: 6) {
                                            if variant.isKrakow {
                                                Text("Archidiecezja Krakowska")
                                                    .font(.caption2.weight(.bold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Capsule().fill(Color.amberGold.opacity(0.25)))
                                                    .foregroundStyle(Color.amberGold)
                                            }
                                            if variant.isDefault {
                                                Text("Domyślny")
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Capsule().fill(Color.white.opacity(0.14)))
                                                    .foregroundStyle(.white.opacity(0.85))
                                            }
                                        }
                                    }
                                }
                            }
                            .disabled(isSavingTomorrow)
                        }
                    } header: {
                        HStack {
                            Text(day.date)
                            if chosenByDate[day.date] != nil || day.chosenCode != nil {
                                Spacer()
                                Text("Zapisano ✓")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.amberGold)
                            }
                        }
                    }
                }

                Section {
                    Text("Dla dni bez własnego wyboru automat o 3:17 wybierze domyślnie Archidiecezję Krakowską lub dzień powszedni. Dni z już zapisanym wyborem nie będą pytać ponownie po skończonej Jutrzni.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Kalendarz wyborów")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Gotowe") { showTomorrowSheet = false }
                }
            }
        }
    }

    private func saveTomorrowChoice(date: String, code: String) async {
        let token = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            tomorrowSaveStatus = "Aby zapisać niestandardowy wybór z telefonu, wklej GitHub Token w Ustawieniach ⚙️."
            return
        }
        isSavingTomorrow = true
        tomorrowSaveStatus = "Zapisywanie wyboru (\(code))…"
        defer { isSavingTomorrow = false }

        let apiURLString = "https://api.github.com/repos/filip-solecki/jutrznia-carplay/contents/choices/\(date).txt"
        guard let url = URL(string: apiURLString) else { return }

        do {
            // Check if file already exists to get its SHA
            var getReq = URLRequest(url: url)
            getReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            getReq.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            var existingSHA: String?
            if let (getData, getResp) = try? await URLSession.shared.data(for: getReq),
               let http = getResp as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: getData) as? [String: Any] {
                existingSHA = json["sha"] as? String
            }

            var body: [String: Any] = [
                "message": "Choose Jutrznia variant \(code) for \(date)",
                "content": Data((code + "\n").utf8).base64EncodedString()
            ]
            if let existingSHA { body["sha"] = existingSHA }

            var putReq = URLRequest(url: url)
            putReq.httpMethod = "PUT"
            putReq.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            putReq.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            putReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            putReq.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (_, putResp) = try await URLSession.shared.data(for: putReq)
            if let http = putResp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                tomorrowSaveStatus = "Zapisano! Jutro o 3:17 wygeneruje się wariant \(code)."
            } else {
                tomorrowSaveStatus = "Błąd zapisu na GitHubie — sprawdź uprawnienia tokenu (Contents: Write)."
            }
        } catch {
            tomorrowSaveStatus = "Błąd sieci: \(error.localizedDescription)"
        }
    }

    private func formatTime(_ sec: Double) -> String {
        guard sec.isFinite, !sec.isNaN else { return "0:00" }
        let total = Int(max(0, sec))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private func formatRate(_ rate: Float) -> String {
        if rate == floor(rate) {
            return String(format: "%.1f×", rate)
        }
        let s = String(format: "%.2f", rate)
        return (s.hasSuffix("0") ? String(s.dropLast()) : s) + "×"
    }
}

private extension Color {
    static let amberGold = Color(red: 0.96, green: 0.78, blue: 0.36)
}
