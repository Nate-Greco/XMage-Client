#if os(macOS)
import AppKit
import Foundation
import SwiftUI

/// Minimal native session window. The deck-builder remains the app's main
/// experience; this window makes the verified networking bridge reachable
/// without embedding server credentials in source or defaults.
@MainActor
public struct XMageConnectionView: View {
    @ObservedObject private var controller: XMageSessionController
    @ObservedObject private var status: XMageSessionStatus
    @ObservedObject private var deckSubmission: XMageDeckSubmissionModel

    @State private var primaryHost = "beta.xmage.today"
    @State private var primaryPort = "17171"
    @AppStorage("xmage.connection.username") private var username = ""
    @AppStorage("xmage.connection.userFlag") private var userFlag = "world"
    @State private var password = ""

    public init(
        controller: XMageSessionController,
        deckSubmission: XMageDeckSubmissionModel
    ) {
        self._controller = ObservedObject(wrappedValue: controller)
        self._status = ObservedObject(wrappedValue: controller.status)
        self._deckSubmission = ObservedObject(wrappedValue: deckSubmission)
    }

    public var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                windowHeader
                connectionForm
                connectionActions

                XMageSessionOverviewView(state: controller.clientState)
                XMageGamePromptResponseView(controller: controller)
                XMageLobbyTablesView(
                    controller: controller,
                    status: status,
                    deckSubmission: deckSubmission
                )

            }
            .padding(24)
            .frame(maxWidth: 1160, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(minWidth: 820, minHeight: 760)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("XMage Server")
        .onDisappear {
            // Closing the dedicated connection window is equivalent to an
            // explicit disconnect; do not leave the listener or lease running.
            Task { await controller.disconnect() }
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.willSleepNotification
            )
        ) { _ in
            Task { await controller.handleSystemSleep() }
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.didWakeNotification
            )
        ) { _ in
            controller.handleSystemWake()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.willTerminateNotification
            )
        ) { _ in
            Task { await controller.disconnect() }
        }
    }

    private var windowHeader: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("XMage Server")
                    .font(.title2.weight(.semibold))
                Text("Choose your player name, configure the server, and manage your session.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            connectionStatusBadge
        }
        .padding(.bottom, 2)
    }

    private var connectionStatusBadge: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(
                    status.isConnected
                        ? Color.green
                        : (status.isConnecting ? Color.orange : Color.secondary)
                )
                .frame(width: 9, height: 9)

            Text(
                status.isConnected
                    ? "Connected"
                    : (status.isConnecting ? "Connecting" : "Disconnected")
            )
            .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(
            (status.isConnected ? Color.green : (status.isConnecting ? Color.orange : Color.secondary))
                .opacity(0.12),
            in: Capsule()
        )
    }

    private var connectionForm: some View {
        LazyVGrid(
            columns: [
                GridItem(.flexible(minimum: 360), spacing: 16),
                GridItem(.flexible(minimum: 300), spacing: 16)
            ],
            alignment: .leading,
            spacing: 16
        ) {
            accountSettingsCard
            serverSettingsCard
        }
    }

    private var accountSettingsCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 15) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Player username")
                        .font(.subheadline.weight(.semibold))

                    TextField("Enter your player name", text: $username)
                        .font(.body.weight(.medium))
                        .textFieldStyle(.roundedBorder)
                        .disabled(connectionSettingsLocked)
                        .accessibilityLabel("XMage username")

                    Text("This is the name other players will see.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Password")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)

                    SecureField("Leave blank for the public beta", text: $password)
                        .font(.body)
                        .textFieldStyle(.roundedBorder)
                        .disabled(connectionSettingsLocked)
                }

                Picker("User's flag", selection: $userFlag) {
                    ForEach(availableUserFlags) { flag in
                        Text("\(flag.symbol)  \(flag.name)")
                            .tag(flag.code)
                    }
                }
                .pickerStyle(.menu)
                .disabled(connectionSettingsLocked)

                Text(connectionSettingsLocked
                    ? "Disconnect to edit your account details."
                    : "Your player name is saved on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Player account", systemImage: "person.crop.circle")
                .font(.headline)
        }
        .frame(maxWidth: .infinity, minHeight: 250, alignment: .topLeading)
    }

    private var serverSettingsCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 13) {
                Text("Primary server")
                    .font(.subheadline.weight(.semibold))

                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Host")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("beta.xmage.today", text: $primaryHost)
                            .textFieldStyle(.roundedBorder)
                            .disabled(connectionSettingsLocked)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Port")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("17171", text: $primaryPort)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 92)
                            .disabled(connectionSettingsLocked)
                    }
                }

                Text("Default: beta.xmage.today on port 17171.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Server settings", systemImage: "server.rack")
                .font(.headline)
        }
        .frame(maxWidth: .infinity, minHeight: 250, alignment: .topLeading)
    }

    private var connectionActions: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(status.isConnected ? "Session is active" : "Ready to connect")
                            .font(.subheadline.weight(.semibold))
                        Text(status.isConnected
                            ? "Disconnect before changing the player account or server."
                            : "Check the username and server address, then connect.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 12)

                    Button(role: .destructive) {
                        Task { await controller.disconnect() }
                    } label: {
                        Label("Disconnect", systemImage: "xmark.circle")
                    }
                    .controlSize(.large)
                    .disabled(!status.isConnected && !status.isConnecting)

                    Button {
                        connect()
                    } label: {
                        if status.isConnecting {
                            ProgressView()
                                .controlSize(.small)
                                .frame(minWidth: 78)
                        } else {
                            Label("Connect", systemImage: "network")
                                .frame(minWidth: 78)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(status.isConnecting || status.isConnected || !canConnect)
                }

                if let error = status.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.vertical, 4)
        } label: {
            Label("Connection", systemImage: "point.3.connected.trianglepath.dotted")
                .font(.headline)
        }
    }

    private var connectionSettingsLocked: Bool {
        status.isConnected || status.isConnecting
    }

    private var endpointSettings: XMageConnectionEndpointSettings? {
        try? XMageConnectionEndpointSettings(
            primaryHost: primaryHost,
            primaryPort: primaryPort,
            callbackHost: "",
            callbackPort: ""
        )
    }

    private var canConnect: Bool {
        endpointSettings != nil && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var availableUserFlags: [XMageConnectionUserFlag] {
        XMageConnectionUserFlag.all
    }

    private func connectionOptions() throws -> XMageNativeConnectionOptions {
        let endpoints = try XMageConnectionEndpointSettings(
            primaryHost: primaryHost,
            primaryPort: primaryPort,
            callbackHost: "",
            callbackPort: ""
        )
        return XMageNativeConnectionOptions(
            primaryHost: endpoints.primaryHost,
            primaryPort: endpoints.primaryPort,
            callbackHost: endpoints.callbackHost,
            callbackPort: endpoints.callbackPort,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            userFlag: userFlag,
            restoreSessionID: nil,
            clientMajor: 1,
            clientMinor: 4,
            clientRelease: 64,
            clientBuildTime: "",
            clientReleaseInfo: "V1"
        )
    }

    private func connect() {
        Task {
            do {
                try await controller.connectWithRetry(
                    optionsProvider: { try self.connectionOptions() },
                    shouldRetry: XMageNativeSessionError.isRetryableStartupError
                )
            } catch {
                // The controller publishes the same error for presentation.
            }
        }
    }

}

private struct XMageConnectionUserFlag: Identifiable {
    let name: String
    let code: String

    var id: String { code }

    static let all: [XMageConnectionUserFlag] = [
        XMageConnectionUserFlag(name: "Afghanistan", code: "af"),
        XMageConnectionUserFlag(name: "Åland Islands", code: "ax"),
        XMageConnectionUserFlag(name: "Albania", code: "al"),
        XMageConnectionUserFlag(name: "Algeria", code: "dz"),
        XMageConnectionUserFlag(name: "American Samoa", code: "as"),
        XMageConnectionUserFlag(name: "Andorra", code: "ad"),
        XMageConnectionUserFlag(name: "Angola", code: "ao"),
        XMageConnectionUserFlag(name: "Anguilla", code: "ai"),
        XMageConnectionUserFlag(name: "Antarctica", code: "aq"),
        XMageConnectionUserFlag(name: "Antigua and Barbuda", code: "ag"),
        XMageConnectionUserFlag(name: "Argentina", code: "ar"),
        XMageConnectionUserFlag(name: "Armenia", code: "am"),
        XMageConnectionUserFlag(name: "Aruba", code: "aw"),
        XMageConnectionUserFlag(name: "Australia", code: "au"),
        XMageConnectionUserFlag(name: "Austria", code: "at"),
        XMageConnectionUserFlag(name: "Azerbaijan", code: "az"),
        XMageConnectionUserFlag(name: "Bahamas", code: "bs"),
        XMageConnectionUserFlag(name: "Bahrain", code: "bh"),
        XMageConnectionUserFlag(name: "Bangladesh", code: "bd"),
        XMageConnectionUserFlag(name: "Barbados", code: "bb"),
        XMageConnectionUserFlag(name: "Basque", code: "bq"),
        XMageConnectionUserFlag(name: "Belarus", code: "by"),
        XMageConnectionUserFlag(name: "Belgium", code: "be"),
        XMageConnectionUserFlag(name: "Belize", code: "bz"),
        XMageConnectionUserFlag(name: "Benin", code: "bj"),
        XMageConnectionUserFlag(name: "Bermuda", code: "bm"),
        XMageConnectionUserFlag(name: "Bhutan", code: "bt"),
        XMageConnectionUserFlag(name: "Bolivia, Plurinational State of", code: "bo"),
        XMageConnectionUserFlag(name: "Bosnia and Herzegovina", code: "ba"),
        XMageConnectionUserFlag(name: "Botswana", code: "bw"),
        XMageConnectionUserFlag(name: "Bouvet Island", code: "bv"),
        XMageConnectionUserFlag(name: "Brazil", code: "br"),
        XMageConnectionUserFlag(name: "British Indian Ocean Territory", code: "io"),
        XMageConnectionUserFlag(name: "Brunei Darussalam", code: "bn"),
        XMageConnectionUserFlag(name: "Bulgaria", code: "bg"),
        XMageConnectionUserFlag(name: "Burkina Faso", code: "bf"),
        XMageConnectionUserFlag(name: "Burundi", code: "bi"),
        XMageConnectionUserFlag(name: "Cabo Verde", code: "cv"),
        XMageConnectionUserFlag(name: "Cambodia", code: "kh"),
        XMageConnectionUserFlag(name: "Cameroon", code: "cm"),
        XMageConnectionUserFlag(name: "Canada", code: "ca"),
        XMageConnectionUserFlag(name: "Catalonia", code: "catalonia"),
        XMageConnectionUserFlag(name: "Cayman Islands", code: "ky"),
        XMageConnectionUserFlag(name: "Central African Republic", code: "cf"),
        XMageConnectionUserFlag(name: "Chad", code: "td"),
        XMageConnectionUserFlag(name: "Chile", code: "cl"),
        XMageConnectionUserFlag(name: "China", code: "cn"),
        XMageConnectionUserFlag(name: "Christmas Island", code: "cx"),
        XMageConnectionUserFlag(name: "Cocos (Keeling) Islands", code: "cc"),
        XMageConnectionUserFlag(name: "Colombia", code: "co"),
        XMageConnectionUserFlag(name: "Comoros", code: "km"),
        XMageConnectionUserFlag(name: "Congo", code: "cg"),
        XMageConnectionUserFlag(name: "Congo, the Democratic Republic of the", code: "cd"),
        XMageConnectionUserFlag(name: "Cook Islands", code: "ck"),
        XMageConnectionUserFlag(name: "Costa Rica", code: "cr"),
        XMageConnectionUserFlag(name: "Côte d'Ivoire", code: "ci"),
        XMageConnectionUserFlag(name: "Croatia", code: "hr"),
        XMageConnectionUserFlag(name: "Cuba", code: "cu"),
        XMageConnectionUserFlag(name: "Cyprus", code: "cy"),
        XMageConnectionUserFlag(name: "Czechia", code: "cz"),
        XMageConnectionUserFlag(name: "Denmark", code: "dk"),
        XMageConnectionUserFlag(name: "Djibouti", code: "dj"),
        XMageConnectionUserFlag(name: "Dominica", code: "dm"),
        XMageConnectionUserFlag(name: "Dominican Republic", code: "do"),
        XMageConnectionUserFlag(name: "Ecuador", code: "ec"),
        XMageConnectionUserFlag(name: "Egypt", code: "eg"),
        XMageConnectionUserFlag(name: "El Salvador", code: "sv"),
        XMageConnectionUserFlag(name: "England", code: "england"),
        XMageConnectionUserFlag(name: "Equatorial Guinea", code: "gq"),
        XMageConnectionUserFlag(name: "Eritrea", code: "er"),
        XMageConnectionUserFlag(name: "Estonia", code: "ee"),
        XMageConnectionUserFlag(name: "Ethiopia", code: "et"),
        XMageConnectionUserFlag(name: "European Union", code: "europeanunion"),
        XMageConnectionUserFlag(name: "Falkland Islands (Malvinas)", code: "fk"),
        XMageConnectionUserFlag(name: "Faroe Islands", code: "fo"),
        XMageConnectionUserFlag(name: "Fiji", code: "fj"),
        XMageConnectionUserFlag(name: "Finland", code: "fi"),
        XMageConnectionUserFlag(name: "France", code: "fr"),
        XMageConnectionUserFlag(name: "French Guiana", code: "gf"),
        XMageConnectionUserFlag(name: "French Polynesia", code: "pf"),
        XMageConnectionUserFlag(name: "French Southern Territories", code: "tf"),
        XMageConnectionUserFlag(name: "Gabon", code: "ga"),
        XMageConnectionUserFlag(name: "Gambia", code: "gm"),
        XMageConnectionUserFlag(name: "Georgia", code: "ge"),
        XMageConnectionUserFlag(name: "Germany", code: "de"),
        XMageConnectionUserFlag(name: "Ghana", code: "gh"),
        XMageConnectionUserFlag(name: "Gibraltar", code: "gi"),
        XMageConnectionUserFlag(name: "Greece", code: "gr"),
        XMageConnectionUserFlag(name: "Greenland", code: "gl"),
        XMageConnectionUserFlag(name: "Grenada", code: "gd"),
        XMageConnectionUserFlag(name: "Guadeloupe", code: "gp"),
        XMageConnectionUserFlag(name: "Guam", code: "gu"),
        XMageConnectionUserFlag(name: "Guatemala", code: "gt"),
        XMageConnectionUserFlag(name: "Guinea", code: "gn"),
        XMageConnectionUserFlag(name: "Guinea-Bissau", code: "gw"),
        XMageConnectionUserFlag(name: "Guyana", code: "gy"),
        XMageConnectionUserFlag(name: "Haiti", code: "ht"),
        XMageConnectionUserFlag(name: "Heard Island and McDonald Islands", code: "hm"),
        XMageConnectionUserFlag(name: "Holy See", code: "va"),
        XMageConnectionUserFlag(name: "Honduras", code: "hn"),
        XMageConnectionUserFlag(name: "Hong Kong", code: "hk"),
        XMageConnectionUserFlag(name: "Hungary", code: "hu"),
        XMageConnectionUserFlag(name: "Iceland", code: "is"),
        XMageConnectionUserFlag(name: "India", code: "in"),
        XMageConnectionUserFlag(name: "Indonesia", code: "id"),
        XMageConnectionUserFlag(name: "Iran, Islamic Republic of", code: "ir"),
        XMageConnectionUserFlag(name: "Iraq", code: "iq"),
        XMageConnectionUserFlag(name: "Ireland", code: "ie"),
        XMageConnectionUserFlag(name: "Israel", code: "il"),
        XMageConnectionUserFlag(name: "Italy", code: "it"),
        XMageConnectionUserFlag(name: "Jamaica", code: "jm"),
        XMageConnectionUserFlag(name: "Japan", code: "jp"),
        XMageConnectionUserFlag(name: "Jordan", code: "jo"),
        XMageConnectionUserFlag(name: "Kazakhstan", code: "kz"),
        XMageConnectionUserFlag(name: "Kenya", code: "ke"),
        XMageConnectionUserFlag(name: "Kiribati", code: "ki"),
        XMageConnectionUserFlag(name: "Korea, Democratic People's Republic of", code: "kp"),
        XMageConnectionUserFlag(name: "Korea, Republic of", code: "kr"),
        XMageConnectionUserFlag(name: "Kuwait", code: "kw"),
        XMageConnectionUserFlag(name: "Kyrgyzstan", code: "kg"),
        XMageConnectionUserFlag(name: "Lao People's Democratic Republic", code: "la"),
        XMageConnectionUserFlag(name: "Latvia", code: "lv"),
        XMageConnectionUserFlag(name: "Lebanon", code: "lb"),
        XMageConnectionUserFlag(name: "Lesotho", code: "ls"),
        XMageConnectionUserFlag(name: "Liberia", code: "lr"),
        XMageConnectionUserFlag(name: "Libya", code: "ly"),
        XMageConnectionUserFlag(name: "Liechtenstein", code: "li"),
        XMageConnectionUserFlag(name: "Lithuania", code: "lt"),
        XMageConnectionUserFlag(name: "Luxembourg", code: "lu"),
        XMageConnectionUserFlag(name: "Macao", code: "mo"),
        XMageConnectionUserFlag(name: "Macedonia, the former Yugoslav Republic of", code: "mk"),
        XMageConnectionUserFlag(name: "Madagascar", code: "mg"),
        XMageConnectionUserFlag(name: "Malawi", code: "mw"),
        XMageConnectionUserFlag(name: "Malaysia", code: "my"),
        XMageConnectionUserFlag(name: "Maldives", code: "mv"),
        XMageConnectionUserFlag(name: "Mali", code: "ml"),
        XMageConnectionUserFlag(name: "Malta", code: "mt"),
        XMageConnectionUserFlag(name: "Marshall Islands", code: "mh"),
        XMageConnectionUserFlag(name: "Martinique", code: "mq"),
        XMageConnectionUserFlag(name: "Mauritania", code: "mr"),
        XMageConnectionUserFlag(name: "Mauritius", code: "mu"),
        XMageConnectionUserFlag(name: "Mayotte", code: "yt"),
        XMageConnectionUserFlag(name: "Mexico", code: "mx"),
        XMageConnectionUserFlag(name: "Micronesia, Federated States of", code: "fm"),
        XMageConnectionUserFlag(name: "Moldova, Republic of", code: "md"),
        XMageConnectionUserFlag(name: "Monaco", code: "mc"),
        XMageConnectionUserFlag(name: "Mongolia", code: "mn"),
        XMageConnectionUserFlag(name: "Montenegro", code: "me"),
        XMageConnectionUserFlag(name: "Montserrat", code: "ms"),
        XMageConnectionUserFlag(name: "Morocco", code: "ma"),
        XMageConnectionUserFlag(name: "Mozambique", code: "mz"),
        XMageConnectionUserFlag(name: "Myanmar", code: "mm"),
        XMageConnectionUserFlag(name: "Namibia", code: "na"),
        XMageConnectionUserFlag(name: "Nauru", code: "nr"),
        XMageConnectionUserFlag(name: "Nepal", code: "np"),
        XMageConnectionUserFlag(name: "Netherlands", code: "nl"),
        XMageConnectionUserFlag(name: "New Caledonia", code: "nc"),
        XMageConnectionUserFlag(name: "New Zealand", code: "nz"),
        XMageConnectionUserFlag(name: "Nicaragua", code: "ni"),
        XMageConnectionUserFlag(name: "Niger", code: "ne"),
        XMageConnectionUserFlag(name: "Nigeria", code: "ng"),
        XMageConnectionUserFlag(name: "Niue", code: "nu"),
        XMageConnectionUserFlag(name: "Norfolk Island", code: "nf"),
        XMageConnectionUserFlag(name: "Northern Mariana Islands", code: "mp"),
        XMageConnectionUserFlag(name: "Norway", code: "no"),
        XMageConnectionUserFlag(name: "Oman", code: "om"),
        XMageConnectionUserFlag(name: "Pakistan", code: "pk"),
        XMageConnectionUserFlag(name: "Palau", code: "pw"),
        XMageConnectionUserFlag(name: "Palestine, State of", code: "ps"),
        XMageConnectionUserFlag(name: "Panama", code: "pa"),
        XMageConnectionUserFlag(name: "Papua New Guinea", code: "pg"),
        XMageConnectionUserFlag(name: "Paraguay", code: "py"),
        XMageConnectionUserFlag(name: "Peru", code: "pe"),
        XMageConnectionUserFlag(name: "Philippines", code: "ph"),
        XMageConnectionUserFlag(name: "Pitcairn", code: "pn"),
        XMageConnectionUserFlag(name: "Poland", code: "pl"),
        XMageConnectionUserFlag(name: "Portugal", code: "pt"),
        XMageConnectionUserFlag(name: "Puerto Rico", code: "pr"),
        XMageConnectionUserFlag(name: "Qatar", code: "qa"),
        XMageConnectionUserFlag(name: "Reunion", code: "re"),
        XMageConnectionUserFlag(name: "Romania", code: "ro"),
        XMageConnectionUserFlag(name: "Russian Federation", code: "ru"),
        XMageConnectionUserFlag(name: "Rwanda", code: "rw"),
        XMageConnectionUserFlag(name: "Saint Helena, Ascension and Tristan da Cunha", code: "sh"),
        XMageConnectionUserFlag(name: "Saint Kitts and Nevis", code: "kn"),
        XMageConnectionUserFlag(name: "Saint Lucia", code: "lc"),
        XMageConnectionUserFlag(name: "Saint Pierre and Miquelon", code: "pm"),
        XMageConnectionUserFlag(name: "Saint Vincent and the Grenadines", code: "vc"),
        XMageConnectionUserFlag(name: "Samoa", code: "ws"),
        XMageConnectionUserFlag(name: "San Marino", code: "sm"),
        XMageConnectionUserFlag(name: "Sao Tome and Principe", code: "st"),
        XMageConnectionUserFlag(name: "Saudi Arabia", code: "sa"),
        XMageConnectionUserFlag(name: "Scotland", code: "scotland"),
        XMageConnectionUserFlag(name: "Senegal", code: "sn"),
        XMageConnectionUserFlag(name: "Serbia", code: "rs"),
        XMageConnectionUserFlag(name: "Seychelles", code: "sc"),
        XMageConnectionUserFlag(name: "Sierra Leone", code: "sl"),
        XMageConnectionUserFlag(name: "Singapore", code: "sg"),
        XMageConnectionUserFlag(name: "Slovakia", code: "sk"),
        XMageConnectionUserFlag(name: "Slovenia", code: "si"),
        XMageConnectionUserFlag(name: "Solomon Islands", code: "sb"),
        XMageConnectionUserFlag(name: "Somalia", code: "so"),
        XMageConnectionUserFlag(name: "South Africa", code: "za"),
        XMageConnectionUserFlag(name: "South Georgia and the South Sandwich Islands", code: "gs"),
        XMageConnectionUserFlag(name: "Spain", code: "es"),
        XMageConnectionUserFlag(name: "Sri Lanka", code: "lk"),
        XMageConnectionUserFlag(name: "Sudan", code: "sd"),
        XMageConnectionUserFlag(name: "Suriname", code: "sr"),
        XMageConnectionUserFlag(name: "Svalbard and Jan Mayen", code: "sj"),
        XMageConnectionUserFlag(name: "Swaziland", code: "sz"),
        XMageConnectionUserFlag(name: "Sweden", code: "se"),
        XMageConnectionUserFlag(name: "Switzerland", code: "ch"),
        XMageConnectionUserFlag(name: "Syrian Arab Republic", code: "sy"),
        XMageConnectionUserFlag(name: "Taiwan", code: "tw"),
        XMageConnectionUserFlag(name: "Tajikistan", code: "tj"),
        XMageConnectionUserFlag(name: "Tanzania, United Republic of", code: "tz"),
        XMageConnectionUserFlag(name: "Thailand", code: "th"),
        XMageConnectionUserFlag(name: "Timor-Leste", code: "tl"),
        XMageConnectionUserFlag(name: "Togo", code: "tg"),
        XMageConnectionUserFlag(name: "Tokelau", code: "tk"),
        XMageConnectionUserFlag(name: "Tonga", code: "to"),
        XMageConnectionUserFlag(name: "Trinidad and Tobago", code: "tt"),
        XMageConnectionUserFlag(name: "Tunisia", code: "tn"),
        XMageConnectionUserFlag(name: "Turkey", code: "tr"),
        XMageConnectionUserFlag(name: "Turkmenistan", code: "tm"),
        XMageConnectionUserFlag(name: "Turks and Caicos Islands", code: "tc"),
        XMageConnectionUserFlag(name: "Tuvalu", code: "tv"),
        XMageConnectionUserFlag(name: "Uganda", code: "ug"),
        XMageConnectionUserFlag(name: "Ukraine", code: "ua"),
        XMageConnectionUserFlag(name: "United Arab Emirates", code: "ae"),
        XMageConnectionUserFlag(name: "United Kingdom of Great Britain and Northern Ireland", code: "gb"),
        XMageConnectionUserFlag(name: "United States Minor Outlying Islands", code: "um"),
        XMageConnectionUserFlag(name: "United States of America", code: "us"),
        XMageConnectionUserFlag(name: "Uruguay", code: "uy"),
        XMageConnectionUserFlag(name: "Uzbekistan", code: "uz"),
        XMageConnectionUserFlag(name: "Vanuatu", code: "vu"),
        XMageConnectionUserFlag(name: "Venezuela, Bolivarian Republic of", code: "ve"),
        XMageConnectionUserFlag(name: "Viet Nam", code: "vn"),
        XMageConnectionUserFlag(name: "Virgin Islands, British", code: "vg"),
        XMageConnectionUserFlag(name: "Virgin Islands, U.S.", code: "vi"),
        XMageConnectionUserFlag(name: "Wales", code: "wales"),
        XMageConnectionUserFlag(name: "Wallis and Futuna", code: "wf"),
        XMageConnectionUserFlag(name: "World", code: "world"),
        XMageConnectionUserFlag(name: "Western Sahara", code: "eh"),
        XMageConnectionUserFlag(name: "Yemen", code: "ye"),
        XMageConnectionUserFlag(name: "Zambia", code: "zm"),
        XMageConnectionUserFlag(name: "Zimbabwe", code: "zw"),
        XMageConnectionUserFlag(name: "Agender", code: "agender"),
        XMageConnectionUserFlag(name: "Aromantic", code: "aro"),
        XMageConnectionUserFlag(name: "Asexual", code: "asexual"),
        XMageConnectionUserFlag(name: "Bisexual", code: "bisexual"),
        XMageConnectionUserFlag(name: "Catgender", code: "catgender"),
        XMageConnectionUserFlag(name: "Demisexual", code: "demi"),
        XMageConnectionUserFlag(name: "Gay", code: "gay"),
        XMageConnectionUserFlag(name: "Genderfluid", code: "genderfluid"),
        XMageConnectionUserFlag(name: "Genderqueer", code: "genderqueer"),
        XMageConnectionUserFlag(name: "Intersex", code: "intersex"),
        XMageConnectionUserFlag(name: "Lesbian", code: "lesbian"),
        XMageConnectionUserFlag(name: "LGBT", code: "lgbt"),
        XMageConnectionUserFlag(name: "Nonbinary", code: "nb"),
        XMageConnectionUserFlag(name: "Pansexual", code: "pan"),
        XMageConnectionUserFlag(name: "Transgender", code: "trans")
    ]

    var symbol: String {
        switch code {
        case "world":
            return "🌐"
        case "europeanunion":
            return "🇪🇺"
        case "england", "scotland", "wales":
            return "🇬🇧"
        case "catalonia", "bq":
            return "🏴"
        default:
            guard Locale.isoRegionCodes.contains(code.uppercased()) else {
                return "🏳️‍🌈"
            }
            let indicators = code.uppercased().unicodeScalars.map {
                UnicodeScalar(0x1F1E6 + ($0.value - 0x41))!
            }
            return String(String.UnicodeScalarView(indicators))
        }
    }
}

private struct XMageSessionOverviewView: View {
    let state: XMageSessionClientState

    private var visiblePlayers: [XMageGamePlayerSnapshot] {
        state.gameSnapshot?.playerViews?.compactMap { $0 } ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Session overview", systemImage: "rectangle.stack")
                    .font(.headline)
                Spacer()
                Text(state.phase.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if let game = state.gameSnapshot {
                HStack(spacing: 14) {
                    if let turn = game.turn {
                        Label("Turn \(turn)", systemImage: "arrow.clockwise")
                    }
                    if let phase = game.phase {
                        Text(phase.replacingOccurrences(of: "_", with: " "))
                    }
                    if let step = game.step {
                        Text(step.replacingOccurrences(of: "_", with: " "))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack {
                    if let active = game.activePlayerName {
                        Label("Active: \(active)", systemImage: "person.fill")
                    }
                    if let priority = game.priorityPlayerName {
                        Label("Priority: \(priority)", systemImage: "bolt.fill")
                    }
                }
                .font(.caption)

                if !visiblePlayers.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(Array(visiblePlayers.enumerated()), id: \.offset) { entry in
                            let player = entry.element
                            HStack {
                                Text(player.name ?? "Unknown player")
                                    .fontWeight(player.isActive == true ? .semibold : .regular)
                                Spacer()
                                if let life = player.life {
                                    Label("\(life)", systemImage: "heart.fill")
                                }
                                if let hand = player.handCount {
                                    Label("\(hand)", systemImage: "hand.raised.fill")
                                }
                                if let library = player.libraryCount {
                                    Label("\(library)", systemImage: "books.vertical")
                                }
                                if player.hasPriority == true {
                                    Text("Priority")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.tint)
                                }
                            }
                            .font(.caption)
                        }
                    }
                }
            } else if let draft = state.draftSnapshot {
                HStack(spacing: 14) {
                    if let booster = draft.draftView?.boosterNum {
                        Text("Booster \(booster)")
                    }
                    if let card = draft.draftView?.cardNum {
                        Text("Pick \(card)")
                    }
                    if draft.draftPickView?.picking == true {
                        Text("Choose a card")
                            .foregroundStyle(.tint)
                    }
                    if let timeout = draft.draftPickView?.timeout {
                        Text("\(timeout)s")
                            .monospacedDigit()
                    }
                }
                .font(.subheadline)
            } else if let result = state.gameResult {
                Text(result.won == true ? "Victory" : (result.won == false ? "Game complete" : "Game result received"))
                    .font(.subheadline.weight(.semibold))
                if let detail = result.additionalInfo, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Waiting for lobby, draft, or game state callbacks.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let prompt = state.latestPrompt {
                VStack(alignment: .leading, spacing: 3) {
                    Text(prompt.title ?? prompt.kind.replacingOccurrences(of: "prompt.", with: "").replacingOccurrences(of: "_", with: " "))
                        .font(.subheadline.weight(.semibold))
                    if let message = prompt.message, !message.isEmpty {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let minimum = prompt.minimum, let maximum = prompt.maximum {
                        Text("Allowed range: \(minimum)–\(maximum)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !prompt.buttons.isEmpty {
                        Text(prompt.buttons.joined(separator: "  •  "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 4)
            }

            if let information = state.latestPersonalGameInformation,
               let message = information.message, !message.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text("Game message")
                        .fontWeight(.semibold)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(message)
                            .lineLimit(3)
                        if let turn = information.gameView?.turn {
                            Text("Turn \(turn)")
                                .font(.caption2)
                                .monospacedDigit()
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if let chat = state.latestChat,
               let message = chat.message, !message.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Text(chat.username ?? "Chat")
                        .fontWeight(.semibold)
                    Text(message)
                        .lineLimit(2)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct XMageGamePromptResponseView: View {
    @ObservedObject var controller: XMageSessionController

    @State private var amountText = ""
    @State private var multiAmountTextValues: [String: String] = [:]
    @State private var choiceSearchText = ""
    @State private var choiceSpecialMode = false
    @State private var isSubmitting = false
    @State private var responseMessage: String?

    private var prompt: XMageGamePromptSnapshot? {
        controller.clientState.latestPrompt
    }

    private var amountValue: Int? {
        Int(amountText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func multiAmountKey(_ prompt: XMageGamePromptSnapshot, index: Int) -> String {
        "\(prompt.sessionGeneration):\(prompt.messageID):\(index)"
    }

    private func multiAmountBinding(
        _ prompt: XMageGamePromptSnapshot,
        index: Int
    ) -> Binding<String> {
        let item = prompt.multiAmountMessages[index]
        let key = multiAmountKey(prompt, index: index)
        let defaultValue = item.defaultValue ?? item.minimum
        return Binding(
            get: { multiAmountTextValues[key] ?? String(defaultValue) },
            set: { multiAmountTextValues[key] = $0 }
        )
    }

    private func multiAmountValues(_ prompt: XMageGamePromptSnapshot) -> [Int]? {
        guard prompt.supportsMultiAmountResponse else { return nil }
        let parsed = prompt.multiAmountMessages.indices.map { index in
            let item = prompt.multiAmountMessages[index]
            let key = multiAmountKey(prompt, index: index)
            let text = multiAmountTextValues[key] ?? String(item.defaultValue ?? item.minimum)
            return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard parsed.allSatisfy({ $0 != nil }) else { return nil }
        return parsed.compactMap { $0 }
    }

    private func multiAmountValidationMessage(for prompt: XMageGamePromptSnapshot) -> String? {
        guard prompt.supportsMultiAmountResponse,
              let minimum = prompt.minimum,
              let maximum = prompt.maximum else {
            return "This prompt is missing a valid game ID, entry list, or total range."
        }
        guard let values = multiAmountValues(prompt),
              values.count == prompt.multiAmountMessages.count else {
            return "Enter a whole number for every entry."
        }

        var total: Int64 = 0
        for (value, item) in zip(values, prompt.multiAmountMessages) {
            guard value >= item.minimum, value <= item.maximum else {
                return "Each value must stay within its displayed range."
            }
            guard Int32(exactly: value) != nil else {
                return "Each value must fit the supported integer range."
            }
            let (nextTotal, overflow) = total.addingReportingOverflow(Int64(value))
            guard !overflow else {
                return "The total exceeds the supported integer range."
            }
            total = nextTotal
        }
        guard total >= Int64(minimum), total <= Int64(maximum) else {
            return "The total must be from \(minimum) to \(maximum)."
        }
        return nil
    }

    private func multiAmountTotal(_ prompt: XMageGamePromptSnapshot) -> Int64? {
        guard let values = multiAmountValues(prompt) else { return nil }
        var total: Int64 = 0
        for value in values {
            let (nextTotal, overflow) = total.addingReportingOverflow(Int64(value))
            guard !overflow else { return nil }
            total = nextTotal
        }
        return total
    }

    private func validationMessage(for prompt: XMageGamePromptSnapshot) -> String? {
        guard prompt.supportsAmountResponse,
              let minimum = prompt.minimum,
              let maximum = prompt.maximum else {
            return "This prompt is missing a usable game ID or valid amount bounds."
        }
        guard let amountValue else {
            return "Enter a whole number."
        }
        guard amountValue >= minimum, amountValue <= maximum else {
            return "Enter an amount from \(minimum) to \(maximum)."
        }
        guard Int32(exactly: amountValue) != nil else {
            return "The amount is outside the supported integer range."
        }
        return nil
    }

    var body: some View {
        Group {
            if let prompt {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Label(prompt.title ?? "Game prompt", systemImage: "questionmark.circle")
                            .font(.headline)
                        Spacer()
                        Text(prompt.kind.replacingOccurrences(of: "prompt.", with: "").replacingOccurrences(of: "_", with: " "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let message = prompt.message, !message.isEmpty {
                        Text(message)
                            .font(.subheadline)
                    }

                    if prompt.kind == "prompt.user_request" {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(prompt.actionButtons) { button in
                                Button(button.text ?? "Continue") {
                                    Task { await respondToUserRequest(prompt, buttonIndex: button.index) }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(isSubmitting)
                            }
                        }
                    } else if prompt.kind == "prompt.get_amount" {
                        HStack(spacing: 10) {
                            TextField("Amount", text: $amountText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 130)
                                .onSubmit {
                                    Task { await submit(prompt) }
                                }
                            if let minimum = prompt.minimum, let maximum = prompt.maximum {
                                Text("Range: \(minimum)–\(maximum)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Cancel") {
                                Task { await cancel(prompt) }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isSubmitting || !prompt.supportsAmountResponse)
                            Button {
                                Task { await submit(prompt) }
                            } label: {
                                if isSubmitting {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text("Submit")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isSubmitting || validationMessage(for: prompt) != nil)
                        }
                        if let error = validationMessage(for: prompt) {
                            Text(error)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    } else if prompt.kind == "prompt.get_multi_amount" {
                        if prompt.supportsMultiAmountResponse {
                            VStack(alignment: .leading, spacing: 8) {
                                if let header = prompt.header, !header.isEmpty {
                                    Text(header)
                                        .font(.subheadline.weight(.semibold))
                                }
                                ForEach(prompt.multiAmountMessages.indices, id: \.self) { index in
                                    let item = prompt.multiAmountMessages[index]
                                    HStack(spacing: 8) {
                                        Text(item.message ?? "Entry \(index + 1)")
                                            .lineLimit(2)
                                        Spacer(minLength: 8)
                                        TextField(
                                            "Amount",
                                            text: multiAmountBinding(prompt, index: index)
                                        )
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 86)
                                        Text("\(item.minimum)–\(item.maximum)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }
                                }
                                if let minimum = prompt.minimum,
                                   let maximum = prompt.maximum {
                                    HStack {
                                        if let total = multiAmountTotal(prompt) {
                                            Text("Total: \(total)")
                                                .monospacedDigit()
                                        } else {
                                            Text("Total: —")
                                        }
                                        Text("Range: \(minimum)–\(maximum)")
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                        Spacer()
                                    }
                                    .font(.caption)
                                }
                                HStack {
                                    if prompt.canCancel == true {
                                        Button("Cancel") {
                                            Task { await cancelMultiAmount(prompt) }
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(isSubmitting)
                                    }
                                    Spacer()
                                    Button {
                                        Task { await submitMultiAmount(prompt) }
                                    } label: {
                                        if isSubmitting {
                                            ProgressView()
                                                .controlSize(.small)
                                        } else {
                                            Text("Submit")
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(isSubmitting || multiAmountValidationMessage(for: prompt) != nil)
                                }
                                if let error = multiAmountValidationMessage(for: prompt) {
                                    Text(error)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            Text("This multi-amount prompt has invalid or incomplete server bounds.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if prompt.kind == "prompt.ask" {
                        HStack(spacing: 10) {
                            Button("No") {
                                Task { await answer(prompt, value: false) }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isSubmitting || !prompt.supportsBooleanResponse)

                            Button("Yes") {
                                Task { await answer(prompt, value: true) }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isSubmitting || !prompt.supportsBooleanResponse)
                        }
                        if !prompt.supportsBooleanResponse {
                            Text("This question has no valid game ID to receive a response.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    } else if prompt.kind == "prompt.choose_pile" {
                        if prompt.supportsPileResponse,
                           let pile1 = prompt.pile1,
                           let pile2 = prompt.pile2 {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(prompt.message ?? "Choose a pile")
                                    .font(.subheadline)
                                HStack(alignment: .top, spacing: 10) {
                                    pileChoiceButton(prompt, cards: pile1, pile1: true)
                                    pileChoiceButton(prompt, cards: pile2, pile1: false)
                                }
                            }
                        } else {
                            Text("This pile choice is missing a valid game ID or typed pile data.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if prompt.kind == "prompt.choose_choice" {
                        if prompt.supportsChoiceResponse, let choice = prompt.choice {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(choice.message ?? prompt.message ?? "Choose an option")
                                    .font(.subheadline.weight(.semibold))
                                if let subMessage = choice.subMessage, !subMessage.isEmpty {
                                    Text(subMessage)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if choice.searchEnabled {
                                    TextField(
                                        choice.searchText ?? "Search choices",
                                        text: $choiceSearchText
                                    )
                                    .textFieldStyle(.roundedBorder)
                                }
                                if choice.specialEnabled {
                                    Toggle(choice.specialText ?? "Special", isOn: $choiceSpecialMode)
                                    if let hint = choice.specialHint, !hint.isEmpty {
                                        Text(hint)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if let hintType = choice.hintType, !hintType.isEmpty {
                                    Text(hintType)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(filteredChoiceOptions(prompt)) { option in
                                    Button {
                                        Task {
                                            await chooseChoice(
                                                prompt,
                                                optionID: option.id,
                                                special: choiceSpecialMode
                                            )
                                        }
                                    } label: {
                                        HStack {
                                            Text(option.label)
                                            Spacer()
                                            Text(choice.isKeyChoice ? option.responseValue : "")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(isSubmitting)
                                }
                                HStack {
                                    if choice.canCancel {
                                        Button("Cancel") {
                                            Task { await cancelChoice(prompt) }
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(isSubmitting)
                                    }
                                    if choice.specialEnabled && choice.specialCanBeEmpty {
                                        Button("Use special without a selection") {
                                            Task { await submitEmptySpecialChoice(prompt) }
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(isSubmitting || !choiceSpecialMode)
                                    }
                                }
                            }
                        } else {
                            Text("This Choice prompt has no valid options or supported special-empty response.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if prompt.kind == "prompt.choose_ability" {
                        if prompt.supportsAbilityResponse {
                            VStack(alignment: .leading, spacing: 6) {
                                if let gameView = prompt.gameView {
                                    HStack(spacing: 8) {
                                        if let turn = gameView.turn {
                                            Text("Turn \(turn)")
                                                .monospacedDigit()
                                        }
                                        if let phase = gameView.phase {
                                            Text(phase.replacingOccurrences(of: "_", with: " "))
                                        }
                                        if let activePlayer = gameView.activePlayerName {
                                            Text("Active: \(activePlayer)")
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                                ForEach(prompt.abilityChoices) { choice in
                                    Button(choice.label) {
                                        Task { await chooseAbility(prompt, choiceID: choice.id) }
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(isSubmitting)
                                }
                                Button("Cancel") {
                                    Task { await cancelAbility(prompt) }
                                }
                                .buttonStyle(.bordered)
                                .disabled(isSubmitting)
                            }
                        } else {
                            Text("This ability picker has no valid UUID choices to submit.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if prompt.kind == "prompt.target" {
                        if prompt.supportsTargetResponse {
                            VStack(alignment: .leading, spacing: 6) {
                                if prompt.targetOptionsComplete {
                                    ForEach(prompt.targetOptions) { option in
                                        Button {
                                            Task { await chooseTarget(prompt, targetID: option.id) }
                                        } label: {
                                            HStack {
                                                Text(option.label)
                                                Spacer()
                                                if option.isSelected {
                                                    Label("Selected", systemImage: "checkmark.circle.fill")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(isSubmitting)
                                    }
                                } else if !prompt.targetCanFinishSelection {
                                    Text("The server's candidate targets could not all be identified safely.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if prompt.targetCanFinishSelection {
                                    Button(
                                        prompt.targetFinishLabel
                                            ?? (prompt.targetOptions.contains(where: \.isSelected) ? "Done" : "Cancel")
                                    ) {
                                        Task { await finishTargetSelection(prompt) }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(isSubmitting)
                                }
                            }
                        } else {
                            Text("This target prompt is missing a valid game ID or fully identified server-approved targets.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if prompt.kind == "prompt.select" {
                        if prompt.supportsSelectionResponse {
                            VStack(alignment: .leading, spacing: 6) {
                                if prompt.selectionOptionsComplete {
                                    ForEach(prompt.selectionOptions) { option in
                                        Button {
                                            Task { await chooseSelection(prompt, optionID: option.id) }
                                        } label: {
                                            HStack {
                                                Text(option.label)
                                                Spacer()
                                                if option.isSelected {
                                                    Label("Selected", systemImage: "checkmark.circle.fill")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(isSubmitting)
                                    }
                                    if prompt.selectionOptions.isEmpty {
                                        Text("No selectable permanents were advertised.")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } else {
                                    Text("The server's selectable permanents could not all be identified safely.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                HStack {
                                    Button("Done") {
                                        Task { await finishSelection(prompt) }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(isSubmitting)
                                    if prompt.selectionSpecialLabel == "All attack" {
                                        Button("All attack") {
                                            Task { await useSpecialSelection(prompt) }
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(isSubmitting)
                                    }
                                }
                            }
                        } else {
                            Text("This selection prompt is missing a valid game ID or a recognized attacker/blocker option list.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("This prompt type is visible, but its legal response choices are not yet modeled.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let responseMessage {
                        Text(responseMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                .onAppear {
                    reset(for: prompt)
                }
                .onChange(of: prompt.messageID) { _ in
                    reset(for: prompt)
                }
            }
        }
    }

    @MainActor
    private func respondToUserRequest(
        _ prompt: XMageGamePromptSnapshot,
        buttonIndex: Int
    ) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let shouldExit = try await controller.respondToUserRequestButton(
                prompt,
                buttonIndex: buttonIndex
            )
            responseMessage = nil
            if shouldExit {
                NSApplication.shared.terminate(nil)
            }
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    private func reset(for prompt: XMageGamePromptSnapshot) {
        amountText = prompt.minimum.map { String($0) } ?? ""
        multiAmountTextValues = [:]
        choiceSearchText = ""
        choiceSpecialMode = false
        responseMessage = nil
        isSubmitting = false
    }

    @MainActor
    private func submit(_ prompt: XMageGamePromptSnapshot) async {
        guard let amountValue, validationMessage(for: prompt) == nil, !isSubmitting else {
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.submitAmountPrompt(prompt, value: amountValue)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func submitMultiAmount(_ prompt: XMageGamePromptSnapshot) async {
        guard let values = multiAmountValues(prompt),
              multiAmountValidationMessage(for: prompt) == nil,
              !isSubmitting else {
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.submitMultiAmountPrompt(prompt, values: values)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func cancelMultiAmount(_ prompt: XMageGamePromptSnapshot) async {
        guard prompt.supportsMultiAmountResponse,
              prompt.canCancel == true,
              !isSubmitting else {
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.cancelMultiAmountPrompt(prompt)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func answer(_ prompt: XMageGamePromptSnapshot, value: Bool) async {
        guard prompt.supportsBooleanResponse, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.answerBooleanPrompt(prompt, value: value)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func cancel(_ prompt: XMageGamePromptSnapshot) async {
        guard prompt.supportsAmountResponse, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.cancelAmountPrompt(prompt)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    private func pileChoiceButton(
        _ prompt: XMageGamePromptSnapshot,
        cards: [XMagePileCardSnapshot],
        pile1: Bool
    ) -> some View {
        Button {
            Task { await choosePile(prompt, pile1: pile1) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(pile1 ? "Pile 1" : "Pile 2")
                    .font(.subheadline.weight(.semibold))
                Text("\(cards.count) cards")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if cards.isEmpty {
                    Text("Empty pile")
                        .font(.caption)
                } else {
                    ForEach(cards.prefix(8)) { card in
                        Text(card.displayName)
                            .font(.caption)
                            .lineLimit(1)
                    }
                    if cards.count > 8 {
                        Text("+ \(cards.count - 8) more")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        .buttonStyle(.bordered)
        .disabled(isSubmitting)
    }

    @MainActor
    private func choosePile(_ prompt: XMageGamePromptSnapshot, pile1: Bool) async {
        guard prompt.supportsPileResponse, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.choosePilePrompt(prompt, pile1: pile1)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    private func filteredChoiceOptions(_ prompt: XMageGamePromptSnapshot) -> [XMageChoiceOptionSnapshot] {
        guard let choice = prompt.choice else { return [] }
        guard choice.searchEnabled else { return choice.options }
        let query = choiceSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return choice.options }
        return choice.options.filter {
            $0.label.localizedCaseInsensitiveContains(query)
                || $0.responseValue.localizedCaseInsensitiveContains(query)
        }
    }

    @MainActor
    private func chooseChoice(
        _ prompt: XMageGamePromptSnapshot,
        optionID: String,
        special: Bool
    ) async {
        guard prompt.supportsChoiceResponse, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.chooseChoicePrompt(prompt, optionID: optionID, special: special)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func cancelChoice(_ prompt: XMageGamePromptSnapshot) async {
        guard prompt.supportsChoiceResponse, prompt.choice?.canCancel == true, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.cancelChoicePrompt(prompt)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func submitEmptySpecialChoice(_ prompt: XMageGamePromptSnapshot) async {
        guard prompt.supportsChoiceResponse,
              prompt.choice?.specialEnabled == true,
              prompt.choice?.specialCanBeEmpty == true,
              choiceSpecialMode,
              !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.submitEmptySpecialChoicePrompt(prompt)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func chooseAbility(_ prompt: XMageGamePromptSnapshot, choiceID: String) async {
        guard prompt.supportsAbilityResponse, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.chooseAbilityPrompt(prompt, choiceID: choiceID)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func chooseSelection(_ prompt: XMageGamePromptSnapshot, optionID: String) async {
        guard prompt.supportsSelectionResponse,
              prompt.selectionOptionsComplete,
              !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.chooseSelectionPrompt(prompt, optionID: optionID)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func finishSelection(_ prompt: XMageGamePromptSnapshot) async {
        guard prompt.supportsSelectionResponse, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.finishSelectionPrompt(prompt)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func useSpecialSelection(_ prompt: XMageGamePromptSnapshot) async {
        guard prompt.supportsSelectionResponse,
              prompt.selectionKind == .attackers,
              prompt.selectionSpecialLabel == "All attack",
              !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.useSpecialSelectionPrompt(prompt)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func chooseTarget(_ prompt: XMageGamePromptSnapshot, targetID: String) async {
        guard prompt.supportsTargetResponse, prompt.targetOptionsComplete, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.chooseTargetPrompt(prompt, targetID: targetID)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func finishTargetSelection(_ prompt: XMageGamePromptSnapshot) async {
        guard prompt.supportsTargetResponse, prompt.targetCanFinishSelection, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.finishTargetSelectionPrompt(prompt)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func cancelAbility(_ prompt: XMageGamePromptSnapshot) async {
        guard prompt.supportsAbilityResponse, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await controller.cancelAbilityPrompt(prompt)
            responseMessage = nil
        } catch {
            responseMessage = error.localizedDescription
        }
    }
}

struct XMageLobbyTablesView: View {
    @Environment(\.openWindow) private var openWindow

    let controller: XMageSessionController
    @ObservedObject var status: XMageSessionStatus
    @ObservedObject var deckSubmission: XMageDeckSubmissionModel

    @State private var tables: [XMageLobbyTable] = []
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var watchingTableID: String?
    @State private var watchStatusMessage: String?
    @State private var joiningTableID: String?
    @State private var joinPasswords: [String: String] = [:]
    @State private var joinStatusMessage: String?
    @State private var tableNameDraft = "New XMage table"
    @State private var tablePasswordDraft = ""
    @State private var selectedGameType = ""
    @State private var selectedDeckType = ""
    @State private var isCreatingTable = false
    @State private var createStatusMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Main room tables", systemImage: "rectangle.3.group")
                    .font(.headline)
                Spacer()
                Button {
                    Task { await refresh() }
                } label: {
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(!status.isConnected || isLoading)
            }

            if status.isConnected {
                createTableForm
            }

            if !status.isConnected {
                Text("Connect to XMage to browse available tables.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let loadError {
                Text(loadError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            } else if isLoading && tables.isEmpty {
                ProgressView("Loading room tables…")
                    .controlSize(.small)
            } else if tables.isEmpty {
                Text("No tables are currently listed in the main room.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                if let joinStatusMessage {
                    Text(joinStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if let watchStatusMessage {
                    Text(watchStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(tables) { table in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(table.tableName ?? "Unnamed table")
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(table.tableStateText ?? table.tableState ?? "Unknown state")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            HStack(spacing: 10) {
                                if let gameType = table.gameType {
                                    Text(gameType)
                                }
                                if let deckType = table.deckType, deckType != table.gameType {
                                    Text(deckType)
                                }
                                if let seatsInfo = table.seatsInfo {
                                    Text(seatsInfo)
                                }
                                Spacer(minLength: 0)
                                if table.rated == true {
                                    Label("Rated", systemImage: "star.fill")
                                }
                                if table.passworded == true {
                                    Label("Password", systemImage: "lock.fill")
                                }
                                if table.spectatorsAllowed == true {
                                    Text("Spectators allowed")
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                            let names = table.occupiedSeats.compactMap(\.playerName)
                            if !names.isEmpty {
                                Text(names.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            if let info = table.additionalInfoShort, !info.isEmpty {
                                Text(info)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            if let tableID = table.tableId {
                                HStack(spacing: 8) {
                                    if table.passworded == true {
                                        SecureField(
                                            "Table password",
                                            text: Binding(
                                                get: { joinPasswords[tableID] ?? "" },
                                                set: { joinPasswords[tableID] = $0 }
                                            )
                                        )
                                        .textFieldStyle(.roundedBorder)
                                        .frame(maxWidth: 180)
                                    }
                                    Spacer()
                                    Button {
                                        Task { await join(table) }
                                    } label: {
                                        if joiningTableID == tableID {
                                            ProgressView()
                                                .controlSize(.small)
                                        } else {
                                            Label("Join", systemImage: "person.crop.circle.badge.check")
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(
                                        joiningTableID != nil
                                            || watchingTableID != nil
                                            || !status.isConnected
                                            || deckSubmissionError != nil
                                    )
                                    if table.spectatorsAllowed == true {
                                        Button {
                                            Task { await watch(table) }
                                        } label: {
                                            if watchingTableID == tableID {
                                                ProgressView()
                                                    .controlSize(.small)
                                            } else {
                                                Label("Watch", systemImage: "eye")
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .disabled(joiningTableID != nil || watchingTableID != nil || !status.isConnected)
                                    }
                                }
                                if let deckSubmissionError {
                                    Text(deckSubmissionError)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                        }
                        .padding(.vertical, 5)
                        if table.id != tables.last?.id {
                            Divider()
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .task(id: status.isConnected) {
            if status.isConnected {
                configureCreateDefaults()
                await refresh()
            } else {
                tables = []
                loadError = nil
                createStatusMessage = nil
            }
        }
        .onChange(of: status.lobbyOptions) { _, _ in
            configureCreateDefaults()
        }
    }

    @ViewBuilder
    private var createTableForm: some View {
        if let options = status.lobbyOptions,
           !options.gameTypes.isEmpty,
           !options.deckTypes.isEmpty,
           options.playerTypes.contains("HUMAN") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Create a table")
                    .font(.subheadline.weight(.semibold))
                TextField("Table name", text: $tableNameDraft)
                    .textFieldStyle(.roundedBorder)
                HStack(spacing: 10) {
                    Picker("Game", selection: $selectedGameType) {
                        ForEach(options.gameTypes) { option in
                            Text(option.name).tag(option.name)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                    Picker("Deck", selection: $selectedDeckType) {
                        ForEach(options.deckTypes, id: \.self) { deckType in
                            Text(deckType).tag(deckType)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }
                SecureField("Password (optional)", text: $tablePasswordDraft)
                    .textFieldStyle(.roundedBorder)
                Text(deckSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    if let createStatusMessage {
                        Text(createStatusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button {
                        Task { await createTable() }
                    } label: {
                        if isCreatingTable {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Create table", systemImage: "plus")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(
                        isCreatingTable
                            || tableNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || selectedGameType.isEmpty
                            || selectedDeckType.isEmpty
                            || deckSubmissionError != nil
                    )
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        } else {
            Text("This server has not advertised the lobby choices required to create a table.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(8)
        }
    }

    private var normalizedDeckName: String {
        deckSubmission.deckName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Untitled"
            : deckSubmission.deckName
    }

    private var mainDeckEntries: [XMageDeckCardEntry] {
        deckSubmission.mainDeck
    }

    private var sideboardEntries: [XMageDeckCardEntry] {
        deckSubmission.sideboard
    }

    private var deckSubmissionError: String? {
        guard !mainDeckEntries.isEmpty else {
            return "Add at least one main-deck card before creating or joining a table."
        }
        guard (mainDeckEntries + sideboardEntries).allSatisfy({ $0.amount > 0 }) else {
            return "All deck card quantities must be positive."
        }
        guard (mainDeckEntries + sideboardEntries).allSatisfy({
            !$0.cardName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.setCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !$0.cardNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else {
            return "Every selected card needs an exact set code and collector number."
        }
        return nil
    }

    private var deckSummary: String {
        let mainCount = mainDeckEntries.reduce(0) { $0 + $1.amount }
        let sideCount = sideboardEntries.reduce(0) { $0 + $1.amount }
        if let deckSubmissionError {
            return "Current deck: \(deckSubmissionError)"
        }
        return "Deck: \(normalizedDeckName) · \(mainCount) main · \(sideCount) sideboard"
    }

    @MainActor
    private func configureCreateDefaults() {
        guard let options = status.lobbyOptions else { return }
        if !options.gameTypes.contains(where: { $0.name == selectedGameType }) {
            selectedGameType = options.gameTypes.first(where: {
                $0.name.localizedCaseInsensitiveContains("constructed")
            })?.name ?? options.gameTypes.first?.name ?? ""
        }
        if !options.deckTypes.contains(selectedDeckType) {
            selectedDeckType = options.deckTypes.first(where: {
                $0.localizedCaseInsensitiveCompare("standard") == .orderedSame
            }) ?? options.deckTypes.first ?? ""
        }
    }

    @MainActor
    private func createTable() async {
        guard status.isConnected,
              !isCreatingTable,
              !tableNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        isCreatingTable = true
        createStatusMessage = nil
        defer { isCreatingTable = false }
        guard deckSubmissionError == nil else { return }
        do {
            let tableID = try await controller.createTable(
                tableName: tableNameDraft,
                gameType: selectedGameType,
                deckType: selectedDeckType,
                password: tablePasswordDraft.isEmpty ? nil : tablePasswordDraft
            )
            createStatusMessage = "Table created. Joining your human seat…"
            do {
                try await controller.joinTable(
                    tableID: tableID,
                    deckName: normalizedDeckName,
                    cards: mainDeckEntries,
                    sideboard: sideboardEntries,
                    password: tablePasswordDraft
                )
                createStatusMessage = "Table created and joined. Waiting for lobby/game callbacks."
            } catch let joinFailure as XMageNativeSessionError {
                guard case .rpcRejected = joinFailure else {
                    createStatusMessage = "Table created, but the owner join could not be confirmed: \(joinFailure.localizedDescription). The table was left intact because the server may have accepted the join."
                    await refresh()
                    return
                }
                let joinError = joinFailure.localizedDescription
                do {
                    try await controller.removeTable(tableID: tableID)
                    createStatusMessage = "Owner join was rejected; the newly created table was removed: \(joinError)"
                } catch {
                    createStatusMessage = "Table created, but owner join was rejected (\(joinError)) and cleanup failed (\(error.localizedDescription))."
                }
            } catch {
                createStatusMessage = "Table created, but the owner join could not be confirmed: \(error.localizedDescription). The table was left intact because the server may have accepted the join."
            }
            await refresh()
        } catch {
            createStatusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func join(_ table: XMageLobbyTable) async {
        guard let tableID = table.tableId,
              status.isConnected,
              joiningTableID == nil,
              deckSubmissionError == nil else {
            return
        }
        joiningTableID = tableID
        joinStatusMessage = nil
        defer { joiningTableID = nil }
        do {
            try await controller.joinTable(
                tableID: tableID,
                deckName: normalizedDeckName,
                cards: mainDeckEntries,
                sideboard: sideboardEntries,
                password: joinPasswords[tableID] ?? ""
            )
            joinStatusMessage = "Joined \(table.tableName ?? "table"). Waiting for lobby/game callbacks."
            await refresh()
        } catch {
            joinStatusMessage = "Could not join \(table.tableName ?? "table"): \(error.localizedDescription)"
        }
    }

    @MainActor
    private func watch(_ table: XMageLobbyTable) async {
        guard status.isConnected, table.spectatorsAllowed == true, watchingTableID == nil else {
            return
        }
        watchingTableID = table.id
        watchStatusMessage = nil
        defer { watchingTableID = nil }
        do {
            try await controller.watchTable(tableID: table.id)
            watchStatusMessage = "Watch request accepted for \(table.tableName ?? "table"). Opening the Battlefield window."
            openWindow(id: "battlefield-preview")
        } catch {
            watchStatusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func refresh() async {
        guard status.isConnected, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            tables = try await controller.listTables()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }
}
#endif
