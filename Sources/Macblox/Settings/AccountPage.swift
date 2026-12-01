import MacbloxCore
import SwiftUI

struct AccountPage: View {
    let model: AppModel

    @State private var consent = false
    @State private var accounts: [Account] = []
    @State private var activeID: Int?
    @State private var pasting = false
    @State private var cookie = ""
    private static var validatedThisRun = false

    var body: some View {
        let settings = model.settings
        let hasAccount = accounts.contains { $0.userId == activeID }
        let regionOn = model.value(Settings.regionEnabled)

        PageScaffold(title: "Account", message: "Switch between Roblox accounts and choose where you play.") {
            SectionTitle("Roblox Accounts", note: "Cookies are stored in your macOS keychain and only ever sent to roblox.com.")
            if !consent {
                OptionCard("Keychain access",
                           "\(AppInfo.name) can store account cookies in your keychain, and import the account the Roblox app is signed in to. Nothing is read until you allow it.") {
                    Button("Allow") { Task { await allowKeychain() } }
                        .glassButton(prominent: true)
                }
            } else {
                if accounts.isEmpty {
                    Text("No accounts connected.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .card()
                }
                ForEach(accounts, id: \.userId) { account in row(account) }
                CardColumns {
                    ActionCard("Sign in", "On roblox.com.", symbol: "person.badge.plus") { Task { await signIn() } }
                    ActionCard("Import", "From the Roblox app.", symbol: "square.and.arrow.down") {
                        Task { await importFromRoblox() }
                    }
                    ActionCard("Paste cookie", "Advanced.", symbol: "doc.on.clipboard") {
                        cookie = ""
                        pasting = true
                    }
                }
            }

            SectionTitle("Server Region", note: "Join servers close to you for better ping.")
            ToggleCard("Choose a server region",
                       hasAccount ? "Find a server in your region before joining a game." : "Connect a Roblox account first.",
                       isOn: Binding {
                           regionOn
                       } set: { value in
                           if value && !settings[Settings.contributionConsent] {
                               Task { await askToContribute() }
                           } else {
                               model.binding(Settings.regionEnabled).wrappedValue = value
                           }
                       })
                .disabled(!hasAccount)
            OptionCard("Preferred region", "Automatic lets Roblox choose.") {
                Picker("Preferred region", selection: model.binding(Settings.preferredRegion)) {
                    ForEach(Region.options, id: \.value) { Text($0.label).tag($0.value) }
                }
                .labelsHidden()
                .frame(width: 180)
            }
            .disabled(!hasAccount || !regionOn)
        }
        .task { await load() }
        .alert("Paste your cookie", isPresented: $pasting) {
            SecureField("_|WARNING:-DO-NOT-SHARE-THIS…", text: $cookie)
            Button("Add") { Task { await addPastedCookie() } }
            Button("Cancel", role: .cancel) { cookie = "" }
        } message: {
            Text("Your .ROBLOSECURITY cookie gives full access to your account. Never share it with anyone.")
        }
    }

    private func row(_ account: Account) -> some View {
        let isActive = account.userId == activeID
        return HStack(spacing: 12) {
            RemoteImage(address: account.avatarUrl, placeholder: "person.fill")
                .frame(width: 38, height: 38)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName)
                if account.isValid {
                    Text("@\(account.username)\(isActive ? " · Active" : "")").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("Session expired. Add the account again.").font(.subheadline).foregroundStyle(.orange)
                }
            }
            Spacer()
            Button(isActive ? "Sign In & Launch" : "Switch & Launch") { Task { await switchTo(account) } }
                .disabled(!account.isValid)
            Button {
                Task { await remove(account) }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Remove account")
            .accessibilityLabel("Remove \(account.displayName)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .card()
    }

    // MARK: - Actions

    private func load() async {
        consent = await model.accounts.hasKeychainConsent
        accounts = await model.accounts.accounts()
        activeID = await model.accounts.activeUserID()
        if consent && !Self.validatedThisRun && !accounts.isEmpty {
            Self.validatedThisRun = true
            await model.accounts.validateAll()
            accounts = await model.accounts.accounts()
        }
    }

    private func allowKeychain() async {
        await model.accounts.grantKeychainConsent()
        do {
            try await model.accounts.detectFromRobloxApp()
        } catch {
            Log.warn("Couldn't import the Roblox app's account: \(error.localizedDescription)", "Accounts")
        }
        await load()
    }

    /// Adds an account and reports how it went.
    private func add(_ work: () async throws -> Account?) async {
        do {
            if let added = try await work() {
                model.show("Account connected", "Signed in as \(added.displayName) (@\(added.username)).")
            }
        } catch {
            Dialog.error(error, title: "Couldn't add the account")
        }
        await load()
    }

    private func signIn() async {
        guard let value = await LoginWindow.signIn() else { return }
        await add { try await model.accounts.add(cookie: value, source: .webview) }
    }

    private func importFromRoblox() async {
        await add {
            guard let account = try await model.accounts.detectFromRobloxApp() else {
                throw APIError(message: "The Roblox app isn't signed in to an account.")
            }
            return account
        }
    }

    private func addPastedCookie() async {
        let value = cookie
        cookie = ""
        await add { try await model.accounts.add(cookie: value, source: .manual) }
    }

    private func remove(_ account: Account) async {
        guard await Dialog.confirm("Remove \(account.displayName)?", "Its cookie is deleted from your keychain.",
                                   action: "Remove", destructive: true) else { return }
        do { try await model.accounts.remove(account.userId) } catch { Dialog.error(error) }
        await load()
    }

    private func switchTo(_ account: Account) async {
        guard !model.launcher.isBusy else {
            await Dialog.show("Close Roblox first", "Accounts can't be switched while Roblox is running.", style: .warning)
            return
        }
        guard await Dialog.confirm(
            "Switch to \(account.displayName)?",
            "Roblox's saved session is removed and Roblox opens signed in as this account. To do this it joins place \(AccountManager.signInPlaceID), the sign-in place AppleBlox uses.",
            action: "Switch & Launch") else { return }
        do {
            try await model.accounts.setActive(account.userId)
            let url = try await model.accounts.signInLaunchURL()
            await model.accounts.clearRobloxAppSession()
            model.launcher.launch(url: url, checkFlags: false)
        } catch {
            Dialog.error(error, title: "Failed to switch account")
        }
        await load()
    }

    private func askToContribute() async {
        let agreed = await Dialog.show(
            "Share server data with RoValra?",
            "Region selection uses RoValra's server database. In exchange, \(AppInfo.name) sends it the ID, place and datacenter of servers it looks up. No account details are sent.",
            buttons: [.init("Agree"), .init("Decline")]) == 0
        if agreed {
            model.settings[Settings.contributionConsent] = true
            model.binding(Settings.regionEnabled).wrappedValue = true
        } else {
            model.refresh()
        }
    }
}
