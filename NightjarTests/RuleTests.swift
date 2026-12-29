import Foundation
import Testing
@testable import Nightjar

@MainActor
struct RuleTests {
    private let inbox: Set<String> = ["INBOX", "CATEGORY_PERSONAL"], sam = MailContact(name: "Sam", address: "a@example.com")
    private let work = Mailbox.label(id: "id-Work")

    /// All from the same moment, so they stay in the order they are given.
    private static let today = Date.now
    private func thread(_ id: String, _ labels: Set<String>...) -> MailThread {
        MailThread(id: id, sender: id, subject: id, snippet: "", date: Self.today - 60, messages: labels.enumerated().map { MessageRef(id: "\(id)\($0)", labels: $1) })
    }
    private func opened(_ service: ControlledService, _ settings: AppSettings? = nil) async -> MailStore {
        await service.setLabels("Work", "Home")
        let store = MailStore(service: service, address: "me@example.com", settings: settings, retryDelay: .seconds(600))
        await store.start()
        await store.settle()
        return store
    }
    private func rule(_ id: String, _ label: String, from address: String = "a@example.com") -> SenderRule { SenderRule(id: id, address: address, labelID: label, skipsInbox: !label.hasPrefix("CATEGORY")) }
    private func places(_ service: ControlledService) async -> [String] { await service.senderRules.map(\.labelID) }

    /// In the inbox, in the inbox with the label already, archived, archived with the label, from someone else, and in Spam and Bin.
    private func mixed() async -> ControlledService {
        let service = ControlledService([thread("new", inbox.union(["UNREAD"])), thread("both", inbox.union(["id-Work"])), thread("old", ["CATEGORY_UPDATES"]), thread("done", ["id-Work"]),
                                         thread("other", inbox), thread("s", ["SPAM"]), thread("t", ["TRASH"])])
        await service.setSender("b@example.com", of: "other0")
        return service
    }
    /// As the button does: the message goes first.
    private func undo(_ store: MailStore) {
        guard let toast = store.toast else { return }
        store.dismissToast(toast.id)
        toast.undo?()
    }
    private func labels(_ service: ControlledService) async -> [Set<String>] { await service.threads.flatMap(\.messages).map(\.labels) }

    // MARK: Moving what is already here

    @Test func everyEmailMovesToALabelAndUndoIsExact() async throws {
        let service = await mixed(), store = await opened(service), before = await labels(service)
        store.moveAll(from: sam, to: work)
        #expect(store.toast?.text == "Moving emails from Sam to Work…")
        await store.settle()
        #expect(await labels(service) == [["CATEGORY_PERSONAL", "UNREAD", "id-Work"], ["CATEGORY_PERSONAL", "id-Work"], ["CATEGORY_UPDATES", "id-Work"], ["id-Work"], inbox, ["SPAM"], ["TRASH"]])
        #expect(store.threads.map(\.id) == ["other"] && store.toast?.text == "3 emails moved to Work")
        #expect(await service.senderRules.isEmpty)
        store.show(work)
        #expect(Set(store.threads.map(\.id)).isSuperset(of: ["new", "both"]))
        await store.settle()
        undo(store)
        await store.settle()
        #expect(await labels(service) == before)
    }

    @Test func aCategorySortsOnlyWhatIsInTheInbox() async throws {
        let service = await mixed(), store = await opened(service), before = await labels(service)
        store.moveAll(from: sam, to: .social)
        await store.settle()
        #expect(await labels(service) == [["INBOX", "CATEGORY_SOCIAL", "UNREAD"], ["INBOX", "CATEGORY_SOCIAL", "id-Work"], ["CATEGORY_UPDATES"], ["id-Work"], inbox, ["SPAM"], ["TRASH"]])
        #expect(store.toast?.text == "2 emails moved to Social")
        undo(store)
        await store.settle()
        #expect(await labels(service) == before)
        // Already there.
        store.moveAll(from: sam, to: .primary)
        await store.settle()
        #expect(store.toast?.text == "No emails to move" && store.toast?.undo == nil)
    }

    @Test func movingWaitsForAConnection() async throws {
        let service = await mixed(), store = await opened(service)
        await service.setOffline(true)
        store.moveAll(from: sam, to: work)
        await store.settle()
        #expect(store.waitingChanges == 1 && store.toast?.undo != nil)
        await service.setOffline(false)
        await store.refresh()
        await store.settle()
        #expect(await service.labels(of: "old0") == ["CATEGORY_UPDATES", "id-Work"])
        #expect(store.waitingChanges == 0 && store.toast?.text == "3 emails moved to Work")
    }

    /// 1,000 go through, and the answer to the rest is lost though they went through too.
    @Test func aLostAnswerPartwayStillUndoesExactly() async throws {
        let service = ControlledService((0..<1200).map { thread("t\($0)-", $0 % 3 == 0 ? inbox.union(["id-Work"]) : $0 % 3 == 1 ? inbox : []) })
        await service.page(size: 20, error: nil)
        let store = await opened(service), before = await labels(service)
        await service.loseAnswer(to: 2)
        store.moveAll(from: sam, to: work)
        await store.settle()
        #expect(store.waitingChanges == 1)
        #expect(await labels(service).allSatisfy { $0.contains("id-Work") && !$0.contains("INBOX") })
        undo(store)
        await store.settle()
        #expect(await labels(service) == before)
    }

    @Test func undoWhileStillLookingMovesNothing() async throws {
        let service = await mixed(), store = await opened(service), before = await labels(service)
        await service.finding.close()
        store.moveAll(from: sam, to: work)
        await service.finding.waitForArrival()
        undo(store)
        await service.finding.open()
        await store.settle()
        #expect(await labels(service) == before)
        #expect(await service.changes == 0)
    }

    @Test func yourOwnEmailsAreNotMoved() async throws {
        let service = await mixed(), store = await opened(service), me = MailContact(name: "Me", address: "ME@example.com")
        store.moveAll(from: me, to: work)
        #expect(await store.setRule(for: me, to: work, movingExisting: true) != nil)
        await store.settle()
        #expect(await service.searches == 0)
        #expect(await service.ruleLog.isEmpty)
        store.showSender(me)
        #expect(try store.isOwn(#require(store.sender)))
        store.showSender(sam)
        #expect(try !store.isOwn(#require(store.sender)))
        await store.settle()
    }

    // MARK: Rules

    @Test func aRuleWithoutMovingLeavesMailAlone() async throws {
        let service = await mixed(), store = await opened(service)
        #expect(await store.setRule(for: sam, to: work, movingExisting: false) == nil)
        await store.settle()
        #expect(await service.senderRules == [rule("rule-1", "id-Work")])
        #expect(await service.changes == 0)
        #expect(store.rules(for: "A@example.com").map(store.place) == ["Work"] && store.toast?.text == "New emails from Sam will go to Work")
        undo(store)
        await store.settle()
        #expect(await service.senderRules.isEmpty)
        #expect(store.rules?.isEmpty == true && store.toast?.text == "The rule for Sam is removed")
    }

    @Test func undoTakesBackTheMoveAndTheRule() async throws {
        let service = await mixed(), store = await opened(service), before = await labels(service)
        #expect(await store.setRule(for: sam, to: work, movingExisting: true) == nil)
        await store.settle()
        #expect(store.toast?.text == "3 emails moved to Work")
        undo(store)
        await store.settle()
        #expect(await labels(service) == before)
        #expect(await service.senderRules.isEmpty)
        #expect(store.toast?.text == "The rule for Sam is removed, and their emails are moving back")
    }

    @Test func aNewRuleIsThereBeforeTheOldOneGoes() async throws {
        let service = await mixed(), theirs = rule("theirs", "id-Home", from: "b@example.com")
        await service.setRules(rule("old", "id-Home"), theirs)
        let store = await opened(service)
        #expect(await store.setRule(for: sam, to: .updates, replacing: rule("old", "id-Home"), movingExisting: true) == nil)
        await store.settle()
        #expect(await service.ruleLog == ["create CATEGORY_UPDATES", "delete old"])
        #expect(await places(service) == ["id-Home", "CATEGORY_UPDATES"])
        undo(store)
        await store.settle()
        #expect(await service.ruleLog.suffix(2) == ["create id-Home", "delete rule-1"])
        #expect(await places(service) == ["id-Home", "id-Home"])
        #expect(await service.senderRules.contains(theirs))
        #expect(store.toast?.text == "New emails from Sam go to Home again, and the others are moving back")
    }

    @Test func aRefusedRuleLeavesTheOldOneAndTheMail() async throws {
        let service = await mixed(), old = rule("old", "id-Home")
        await service.setRules(old)
        let store = await opened(service)
        await service.failRules("create", with: .ruleRefused)
        #expect(await store.setRule(for: sam, to: work, replacing: old, movingExisting: true) == MailError.ruleRefused.errorDescription)
        await store.settle()
        #expect(await service.senderRules == [old])
        #expect(await service.changes == 0)
        #expect(store.rules == [old] && !store.isChangingRules)
        await service.failRules("create", with: nil)
        await service.failRules("delete", with: .offline)
        #expect(await store.setRule(for: sam, to: work, replacing: old, movingExisting: true)?.hasPrefix("The new rule is on, but the old one is still there too.") == true)
        #expect(await places(service) == ["id-Home", "id-Work"])
        #expect(store.rules(for: sam.address).count == 2)
        // Asking again finishes it, without making another.
        await service.failRules("delete", with: nil)
        #expect(await store.setRule(for: sam, to: work, replacing: old, movingExisting: false) == nil)
        #expect(await places(service) == ["id-Work"])
    }

    @Test func aRuleThatCannotBeUndoneSaysSo() async throws {
        let service = await mixed(), store = await opened(service), before = await labels(service)
        #expect(await store.setRule(for: sam, to: work, movingExisting: true) == nil)
        await store.settle()
        await service.failRules("delete", with: .offline)
        undo(store)
        await store.settle()
        #expect(await labels(service) == before)
        #expect(await places(service) == ["id-Work"])
        #expect(store.toast?.text.hasPrefix("Their emails are moving back, but the rule is still on.") == true)
    }

    @Test func undoLeavesARuleChangedSince() async throws {
        let service = await mixed(), later = rule("later", "id-Other")
        await service.setRules(rule("old", "id-Home"))
        let store = await opened(service)
        #expect(await store.setRule(for: sam, to: work, replacing: rule("old", "id-Home"), movingExisting: false) == nil)
        // In Gmail, on another device.
        await service.setRules(later)
        undo(store)
        await store.settle()
        #expect(await service.senderRules == [later])
        #expect(store.toast?.text == "The rule for Sam has changed since, so it stays")
    }

    @Test func removingARuleMovesNothingBack() async throws {
        let service = await mixed(), old = rule("old", "id-Home"), theirs = rule("theirs", "id-Work", from: "b@example.com")
        await service.setRules(old, theirs)
        let store = await opened(service)
        #expect(await store.remove(old, for: sam) == nil)
        #expect(await service.senderRules == [theirs])
        #expect(await service.changes == 0)
        undo(store)
        await store.settle()
        #expect(await places(service) == ["id-Work", "id-Home"])
    }

    @Test func aRuleOutlivesAMoveThatFails() async throws {
        let service = await mixed(), store = await opened(service)
        await service.failChange(1)
        #expect(await store.setRule(for: sam, to: work, movingExisting: true) == nil)
        await store.settle()
        #expect(store.toast?.text.hasPrefix("The rule is on, but the emails you already had weren't moved.") == true)
        undo(store)
        await store.settle()
        #expect(await service.senderRules.isEmpty)
        #expect(store.toast?.text == "The rule for Sam is removed")
    }

    @Test func aMoveGmailNeverConfirmsIsNotCalledUndone() async throws {
        let service = await mixed(), store = await opened(service)
        await service.failChange(1, with: .refusedAfterTrying(400))
        #expect(await store.setRule(for: sam, to: work, movingExisting: true) == nil)
        await store.settle()
        #expect(store.toast?.text.hasPrefix("The rule is on, but Gmail didn't confirm moving the emails you already had.") == true)
        #expect(store.toast?.undo != nil)
    }

    /// The second batch goes through, its answer is lost, and trying again is refused.
    @Test func undoCoversABatchThatWasNeverConfirmed() async throws {
        let service = ControlledService((0..<1200).map { thread("t\($0)-", inbox) })
        await service.page(size: 20, error: nil)
        let store = await opened(service), before = await labels(service)
        await service.loseAnswer(to: 2)
        store.moveAll(from: sam, to: work)
        await store.settle()
        await service.failChange(3)
        await store.refresh()
        await store.settle()
        #expect(store.waitingChanges == 0 && store.toast?.text.hasPrefix("Only 1000 messages were changed.") == true)
        #expect(await labels(service).allSatisfy { $0.contains("id-Work") })
        undo(store)
        await store.settle()
        #expect(await labels(service) == before)
    }

    /// Archived while the move was still being worked out, or sorted once it was done. Undoing the move leaves that alone.
    @Test(arguments: [false, true]) func undoingAMoveLeavesWhatWasDoneSince(isLater: Bool) async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox), thread("c", inbox)]), store = await opened(service)
        if isLater { await service.finding.close() }
        store.moveAll(from: sam, to: work)
        if isLater { await service.finding.waitForArrival() } else { await store.settle(); store.show(.allMail); await store.settle() }
        let moving = try #require(store.toast)
        let first = try #require(store.threads.first { $0.id == "a" })
        if isLater { store.archive([first]) } else { store.move([first], to: .social) }
        await service.finding.open()
        await store.settle()
        // The newer Undo isn't taken away.
        if isLater { #expect(store.toast?.text == "Email archived") }
        moving.undo?()
        await store.settle()
        #expect(await service.labels(of: "a0") == (isLater ? ["CATEGORY_PERSONAL"] : ["INBOX", "CATEGORY_SOCIAL"]))
        #expect(await service.labels(of: "b0") == inbox)
    }

    /// The second is asked for while the first is still looking, and both finish. Then the first is undone.
    @Test func undoingAMoveLeavesALaterMoveAlone() async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox)]), store = await opened(service)
        await service.finding.close()
        store.moveAll(from: sam, to: .social)
        let first = try #require(store.toast)
        await service.finding.waitForArrival()
        store.moveAll(from: sam, to: .promotions)
        await service.finding.open()
        await store.settle()
        #expect(store.toast?.text == "2 emails moved to Promotions")
        first.undo?()
        await store.settle()
        #expect(await labels(service) == [["INBOX", "CATEGORY_PROMOTIONS"], ["INBOX", "CATEGORY_PROMOTIONS"]])
    }

    /// The later one is still looking when the first is undone. If it then fails, the first is undone in full.
    @Test(arguments: [false, true]) func undoingAMoveWaitsToSeeWhatALaterOneFinds(fails: Bool) async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox)]), store = await opened(service)
        store.moveAll(from: sam, to: work)
        await store.settle()
        let first = try #require(store.toast)
        #expect(await labels(service) == [["CATEGORY_PERSONAL", "id-Work"], ["CATEGORY_PERSONAL", "id-Work"]])
        await service.finding.close()
        store.moveAll(from: sam, to: .label(id: "id-Home"))
        await service.finding.waitForArrival()
        first.undo?()
        // Asked for after the Undo, so it doesn't change what that puts back.
        if fails { await service.failChange(2) }
        await service.finding.open()
        await store.settle()
        #expect(await labels(service).allSatisfy { $0 == (fails ? inbox : ["CATEGORY_PERSONAL", "id-Home"]) })
    }

    /// Undone while it is still looking, so it moves nothing, and an earlier Undo needn't leave anything for it.
    @Test func undoingBothMovesPutsEverythingBack() async throws {
        let service = ControlledService([thread("a", inbox)]), store = await opened(service)
        store.moveAll(from: sam, to: work)
        await store.settle()
        let first = try #require(store.toast)
        await service.finding.close()
        store.moveAll(from: sam, to: .label(id: "id-Home"))
        let second = try #require(store.toast)
        await service.finding.waitForArrival()
        first.undo?()
        second.undo?()
        await service.finding.open()
        await store.settle()
        #expect(await labels(service) == [inbox])
    }

    /// The later one is already being sent, or has finished, when both are undone. The first knew to leave it alone.
    @Test(arguments: [false, true], [false, true]) func undoingBothMovesPutsEverythingBackHoweverFarTheyGot(isDone: Bool, isOne: Bool) async throws {
        let service = ControlledService([thread("a", inbox), thread("b", inbox)]), store = await opened(service)
        store.show(.allMail)
        await store.settle()
        store.moveAll(from: sam, to: work)
        await store.settle()
        let first = try #require(store.toast), before = await service.changes
        if !isDone { await service.changing.close() }
        if isOne { store.move([try #require(store.threads.first { $0.id == "a" })], to: UserLabel(id: "id-Home", name: "Home"), from: .allMail) } else { store.moveAll(from: sam, to: .label(id: "id-Home")) }
        let second = try #require(store.toast)
        if isDone { await store.settle() } else { while await service.changes == before { try await Task.sleep(for: .milliseconds(5)) } }
        first.undo?()
        if isDone { await store.settle() }
        second.undo?()
        await service.changing.open()
        await store.settle()
        #expect(await labels(service) == [inbox, inbox])
    }

    /// Archived again after both were undone, so it stays out.
    @Test func undoingBothMovesLeavesWhatWasDoneSince() async throws {
        let service = ControlledService([thread("a", inbox)]), store = await opened(service)
        store.show(.allMail)
        await store.settle()
        store.moveAll(from: sam, to: work)
        await store.settle()
        let first = try #require(store.toast)
        store.moveAll(from: sam, to: .label(id: "id-Home"))
        await store.settle()
        let second = try #require(store.toast)
        first.undo?()
        await store.settle()
        store.move([try #require(store.threads.first)], to: UserLabel(id: "id-Bills", name: "Bills"), from: .allMail)
        await store.settle()
        second.undo?()
        await store.settle()
        #expect(await labels(service) == [["CATEGORY_PERSONAL", "id-Bills"]])
    }

    @Test func undoingARuleCountsWhileItWaits() async throws {
        let service = await mixed(), store = await opened(service)
        #expect(await store.setRule(for: sam, to: work, movingExisting: false) == nil)
        await service.checkingRules.close()
        store.loadRules()
        await service.checkingRules.waitForArrival()
        undo(store)
        #expect(store.unconfirmedChanges == 1)
        await service.checkingRules.open()
        await store.settle()
        #expect(store.unconfirmedChanges == 0)
        #expect(await service.senderRules.isEmpty)
    }

    /// Only part of the later one went through, so only that part is left alone.
    @Test func undoingAMoveReversesWhatALaterOneNeverReached() async throws {
        let service = ControlledService((0..<1200).map { thread("t\($0)-", inbox) })
        await service.page(size: 20, error: nil)
        let store = await opened(service)
        await service.finding.close()
        store.moveAll(from: sam, to: .social)
        let first = try #require(store.toast)
        await service.finding.waitForArrival()
        store.moveAll(from: sam, to: .promotions)
        // The first takes two requests, and the second fails on its last.
        await service.failChange(4)
        await service.finding.open()
        await store.settle()
        first.undo?()
        await store.settle()
        let now = await labels(service)
        #expect(now.count { $0 == ["INBOX", "CATEGORY_PROMOTIONS"] } == 1000 && now.count { $0 == inbox } == 200)
    }

    @Test func rulesAndLabelsBeingChangedCountBeforeSigningOut() async throws {
        let service = await mixed(), store = await opened(service)
        await service.ruling.close()
        let saving = Task { await store.setRule(for: sam, to: work, movingExisting: false) }
        await service.ruling.waitForArrival()
        #expect(store.unconfirmedChanges == 1)
        await service.ruling.open()
        #expect(await saving.value == nil)
        _ = try await store.createLabel("New")
        await store.settle()
        #expect(store.unconfirmedChanges == 0)
    }

    @Test func aRuleMadeSinceARemovalStands() async throws {
        let service = await mixed(), old = rule("old", "id-Home"), later = rule("later", "CATEGORY_SOCIAL")
        await service.setRules(old)
        let store = await opened(service)
        #expect(await store.remove(old, for: sam) == nil)
        await service.setRules(later)
        undo(store)
        await store.settle()
        #expect(await service.senderRules == [later])
        // Another beside the one that was made here.
        await service.setRules()
        #expect(await store.setRule(for: sam, to: work, movingExisting: false) == nil)
        let made = await service.senderRules
        await service.setRules(made[0], later)
        undo(store)
        await store.settle()
        #expect(await service.senderRules == [made[0], later])
    }

    /// Each filter is somebody's choice, so only the one on screen is touched.
    @Test func onlyTheChosenRuleIsChanged() async throws {
        let service = await mixed(), home = rule("home", "id-Home"), other = rule("other", "id-Work")
        await service.setRules(home, other)
        let store = await opened(service)
        #expect(await store.remove(other, for: sam) == nil)
        #expect(await service.senderRules == [home])
        await service.setRules(home, other)
        #expect(await store.setRule(for: sam, to: .social, replacing: home, movingExisting: false) == nil)
        #expect(await places(service) == ["id-Work", "CATEGORY_SOCIAL"])
        // Not known about here, or not what it was: nothing is done.
        await service.setRules(home)
        #expect(await store.setRule(for: sam, to: work, movingExisting: true) == MailError.ruleChanged.errorDescription)
        #expect(await store.remove(rule("home", "id-Work"), for: sam) == MailError.ruleChanged.errorDescription)
        #expect(await store.remove(other, for: sam) == MailError.ruleChanged.errorDescription)
        await store.settle()
        #expect(await service.senderRules == [home])
        #expect(await service.changes == 0)
        #expect(store.rules == [home])
    }

    @Test func mailThatArrivesWhileARuleIsSavedIsNotMoved() async throws {
        let service = ControlledService([thread("a", inbox)]), store = await opened(service)
        await service.ruling.close()
        let saving = Task { await store.setRule(for: sam, to: work, movingExisting: true) }
        await service.ruling.waitForArrival()
        await service.setThreads([thread("a", inbox), MailThread(id: "n", sender: "n", subject: "n", snippet: "", date: .now, messages: [MessageRef(id: "n0", labels: inbox)])])
        await service.ruling.open()
        #expect(await saving.value == nil)
        await store.settle()
        #expect(await service.labels(of: "a0").contains("id-Work"))
        #expect(await service.labels(of: "n0") == inbox)
    }

    // MARK: Permission

    @Test func rulesWaitForPermission() async throws {
        let settings = AppSettings(), service = ControlledService([thread("a", inbox)], asksBeforeRules: true)
        await service.failRules("list", with: .rulesNotAllowed)
        let store = await opened(service, settings), questions = RuleQuestions()
        var goes = 0
        // Without it, the profile works and Gmail isn't asked about rules.
        store.showSender(sam)
        await store.settle()
        #expect(store.sender?.emails?.count == 1 && store.rules == nil && store.rulesError == nil && !store.canSetRules)
        questions.whenAllowed(store) { goes += 1 }
        #expect(goes == 0)
        settings.allowsRules = true
        questions.whenAllowed(store) { goes += 1 }
        #expect(goes == 1)
        // Taken away again in the Google Account: only rules stop, and the next use asks again.
        #expect(await store.setRule(for: sam, to: work, movingExisting: true) == MailError.rulesNotAllowed.errorDescription)
        #expect(!settings.allowsRules && !store.canSetRules && !store.needsSignIn)
        #expect(await service.labels(of: "a0") == inbox)
    }

    @Test func sampleMailHasRules() async throws {
        let store = MailStore(service: SampleMailService(), address: "you@example.com", retryDelay: .seconds(600))
        await store.start()
        await store.settle()
        #expect(store.canSetRules)
        let maya = try #require(store.threads.first?.from), travel = Mailbox.label(id: "L_travel")
        #expect(await store.setRule(for: maya, to: travel, movingExisting: true) == nil)
        await store.settle()
        #expect(store.toast?.text == "3 emails moved to Travel" && store.rules(for: maya.address).map(\.box) == [travel])
        undo(store)
        await store.settle()
        #expect(store.threads.first?.from == maya && store.rules?.isEmpty == true)
    }
}
