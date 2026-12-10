// Every Live service call the app makes, against the real schema, grants and RLS of a local stack.
// Catches what unit tests with in-memory services cannot: a renamed column, a missing grant,
// an upsert that column-level privileges reject, a decoding mismatch.
@testable import AppServices
import FamilyCore
import Foundation
import XCTest

final class LiveServicesTests: XCTestCase {
    private let today = LocalDate(Date(), timeZone: TimeZone(identifier: "UTC")!)

    private func first<T>(_ items: [T], file: StaticString = #filePath, line: UInt = #line) throws -> T {
        try XCTUnwrap(items.first, file: file, line: line)
    }

    private func familyOf(_ user: TestUser) async throws -> UUID {
        try await user.services.family.createFamily(name: "Integration", currency: .eur)
    }

    func testFamilyInvitationAndRoles() async throws {
        let admin = try await TestUser.make("admin")
        let member = try await TestUser.make("member")
        let familyId = try await familyOf(admin)

        let memberships = try await admin.services.family.memberships()
        XCTAssertEqual(memberships.map(\.id), [familyId])
        XCTAssertEqual(memberships.first?.role, .admin)

        let invited = try await admin.services.family.invite(familyId: familyId, email: member.email, role: .adult)
        XCTAssertEqual(invited, ActionRequestOutcome.executed)
        let invitations = try await member.services.family.myInvitations()
        let invitation = try XCTUnwrap(invitations.first { $0.familyId == familyId })
        try await member.services.family.accept(invitation)

        let members = try await admin.services.family.members(of: familyId)
        XCTAssertEqual(Set(members.map(\.userId)), [admin.id, member.id])

        // With one admin a request executes at once; with two, it waits for the other admin.
        let promoted = try await admin.services.family.requestRoleChange(familyId: familyId, userId: member.id, role: .admin)
        XCTAssertEqual(promoted, .executed)
        let demotion = try await admin.services.family.requestRoleChange(familyId: familyId, userId: member.id, role: .adult)
        XCTAssertEqual(demotion, .pendingApproval)
        let request = try first(await member.services.family.pendingApprovals(familyId: familyId))
        do {
            try await admin.services.family.approve(request)
            XCTFail("requester approved their own request")
        } catch let error as AppError {
            XCTAssertEqual(error, .forbidden)
        }
        try await member.services.family.approve(request)
        let roles = try await admin.services.family.members(of: familyId)
        XCTAssertEqual(roles.first { $0.userId == member.id }?.role, .adult)
        let afterApprove = try await admin.services.family.pendingApprovals(familyId: familyId)
        XCTAssertTrue(afterApprove.isEmpty)
    }

    func testOutsiderSeesNothing() async throws {
        let admin = try await TestUser.make("owner")
        let outsider = try await TestUser.make("outsider")
        let familyId = try await familyOf(admin)
        try await admin.services.notes.add(familyId: familyId, title: "Shared", body: "x", isPrivate: false)

        let notes = try await outsider.services.notes.notes(familyId: familyId)
        XCTAssertTrue(notes.isEmpty)
        let members = try await outsider.services.family.members(of: familyId)
        XCTAssertTrue(members.isEmpty)
        let note = try first(await admin.services.notes.notes(familyId: familyId))
        do {
            try await outsider.services.notes.delete(note)
            XCTFail("outsider deleted a note")
        } catch let error as AppError {
            XCTAssertEqual(error, .forbidden)
        }
    }

    func testBudget() async throws {
        let user = try await TestUser.make("budget")
        let familyId = try await familyOf(user)
        let budget = user.services.budget

        let categories = try await budget.categories(familyId: familyId)
        let groceries = try XCTUnwrap(categories.first { $0.kind == .expense })
        let draft = TransactionDraft(amountText: "12.34", currency: .eur, categoryId: groceries.id, occurredOn: today, merchant: "Shop")
        let validated = try draft.validate(baseCurrency: .eur).get()
        let receipt = ReceiptUpload(data: Data("%PDF-1.4 test".utf8), mimeType: "application/pdf", fileExtension: "pdf")
        try await budget.addTransaction(familyId: familyId, validated, receipt: receipt)

        let month = YearMonth(today)
        let transactions = try await budget.transactions(familyId: familyId, month: month)
        XCTAssertEqual(transactions.map(\.amountMinor), [1234])

        try await budget.setBudget(familyId: familyId, categoryId: groceries.id, amountMinor: 50_000, from: month)
        try await budget.setBudget(familyId: familyId, categoryId: groceries.id, amountMinor: 60_000, from: month)
        let budgets = try await budget.budgets(familyId: familyId)
        XCTAssertEqual(budgets.map(\.amountMinor), [60_000])

        try await budget.deleteTransaction(try XCTUnwrap(transactions.first))
        let afterDelete = try await budget.transactions(familyId: familyId, month: month)
        XCTAssertTrue(afterDelete.isEmpty)
    }

    func testListings() async throws {
        let user = try await TestUser.make("listings")
        let familyId = try await familyOf(user)
        let listings = user.services.listings

        let link = try ListingLink(parsing: "https://www.idealista.pt/imovel/12345678/")
        try await listings.add(familyId: familyId, NewListing(link: link, title: "Flat", priceMinor: 25_000_000, areaM2: 80, rooms: 2))
        let listing = try first(await listings.listings(familyId: familyId))
        try await listings.setStatus(listing, .shortlisted)
        try await listings.addCriterion(familyId: familyId, name: "Balcony", weight: 3)
        let criterion = try first(await listings.criteria(familyId: familyId).filter { $0.name == "Balcony" })
        try await listings.setAnswer(familyId: familyId, listingId: listing.id, criterionId: criterion.id, answer: .yes)
        try await listings.setAnswer(familyId: familyId, listingId: listing.id, criterionId: criterion.id, answer: .no)
        let answers = try await listings.answers(familyId: familyId)
        XCTAssertEqual(answers.map(\.answer), [.no])
        try await listings.addComment(familyId: familyId, listingId: listing.id, body: "Nice")
        let comments = try await listings.comments(listingId: listing.id)
        XCTAssertEqual(comments.count, 1)

        let reloaded = try await listings.listings(familyId: familyId)
        XCTAssertEqual(reloaded.first?.status, .shortlisted)
        try await listings.delete(listing)
        let afterDelete = try await listings.listings(familyId: familyId)
        XCTAssertTrue(afterDelete.isEmpty)
    }

    func testChildrenAndSports() async throws {
        let user = try await TestUser.make("children")
        let familyId = try await familyOf(user)
        let children = user.services.children

        let birth = try XCTUnwrap(LocalDate(year: 2022, month: 3, day: 1))
        try await children.add(familyId: familyId, name: "Kid", birthDate: birth, sex: .unspecified, bloodType: nil, allergies: "None")
        let child = try first(await children.children(familyId: familyId))
        try await children.record(familyId: familyId, childId: child.id, vaccine: "mmr", dose: 1, on: today)
        try await children.measure(familyId: familyId, childId: child.id, on: today, heightMm: 950, weightG: 14_000)
        try await children.addIllness(familyId: familyId, childId: child.id, title: "Cold", startedOn: today)
        let vaccinations = try await children.vaccinations(childId: child.id)
        let measurements = try await children.measurements(childId: child.id)
        let illnesses = try await children.illnesses(childId: child.id)
        XCTAssertEqual([vaccinations.count, measurements.count, illnesses.count], [1, 1, 1])

        let sports = user.services.sports
        try await sports.add(familyId: familyId, NewChildSport(childId: child.id, kind: .training, title: "Swim", location: nil,
                                                              weekday: 2, onDate: nil, startMinute: 17 * 60, durationMinutes: 60, untilDate: nil))
        try await sports.add(familyId: familyId, NewChildSport(childId: child.id, kind: .event, title: "Gala", location: "Pool",
                                                              weekday: nil, onDate: today, startMinute: 10 * 60, durationMinutes: 120, untilDate: nil))
        let all = try await sports.sports(familyId: familyId)
        XCTAssertEqual(all.count, 2)
        try await sports.delete(try XCTUnwrap(all.first))

        try await children.delete(child)
        let afterDelete = try await children.children(familyId: familyId)
        XCTAssertTrue(afterDelete.isEmpty)
    }

    func testGoalsAndNotes() async throws {
        let user = try await TestUser.make("goals")
        let familyId = try await familyOf(user)
        let goals = user.services.goals

        try await goals.add(familyId: familyId, NewGoal(kind: .weight, title: "Run", unit: "kg", start: 90, target: 80,
                                                       startsOn: today, deadline: nil, isPrivate: true))
        let goal = try first(await goals.goals(familyId: familyId))
        try await goals.log(familyId: familyId, goalId: goal.id, value: 89.5, on: today)
        try await goals.log(familyId: familyId, goalId: goal.id, value: 89, on: today) // same day replaces
        let entries = try await goals.entries(familyId: familyId)
        XCTAssertEqual(entries.map(\.value), [89])
        try await goals.delete(goal)

        let notes = user.services.notes
        try await notes.add(familyId: familyId, title: "Wifi", body: "secret", isPrivate: true)
        var note = try first(await notes.notes(familyId: familyId))
        note.body = "changed"
        note.pinned = true
        try await notes.update(note)
        let reloaded = try await notes.notes(familyId: familyId)
        XCTAssertEqual(reloaded.first?.body, "changed")
        XCTAssertEqual(reloaded.first?.pinned, true)
        try await notes.delete(note)
    }

    func testLoans() async throws {
        let user = try await TestUser.make("loans")
        let familyId = try await familyOf(user)
        let loans = user.services.loans

        try await loans.add(familyId: familyId, NewLoan(title: "Car", lender: "Bank", principalMinor: 1_000_000, currency: .eur,
                                                       annualRate: 0.05, termMonths: 24, firstPaymentOn: today, type: .annuity))
        let loan = try first(await loans.loans(familyId: familyId))
        try await loans.addRateChange(familyId: familyId, loanId: loan.id, from: try XCTUnwrap(today.adding(months: 6)), annualRate: 0.04)
        try await loans.addExtra(familyId: familyId, loanId: loan.id, on: try XCTUnwrap(today.adding(months: 3)), amountMinor: 100_000, strategy: .reduceTerm)
        try await loans.setPaid(familyId: familyId, loanId: loan.id, number: 1, paid: true, on: today)
        let rates = try await loans.rateChanges(familyId: familyId)
        let extras = try await loans.extras(familyId: familyId)
        let paid = try await loans.payments(familyId: familyId)
        XCTAssertEqual([rates.count, extras.count, paid.count], [1, 1, 1])
        try await loans.setPaid(familyId: familyId, loanId: loan.id, number: 1, paid: false, on: today)
        let unpaid = try await loans.payments(familyId: familyId)
        XCTAssertTrue(unpaid.isEmpty)
        try await loans.delete(loan)
    }

    func testTripsAndTasks() async throws {
        let user = try await TestUser.make("trips")
        let familyId = try await familyOf(user)
        let trips = user.services.trips

        try await trips.add(familyId: familyId, NewTrip(title: "Porto", destination: "Porto", startsOn: today,
                                                       endsOn: today.adding(days: 3), currency: .eur, budgetMinor: 100_000))
        let trip = try first(await trips.trips(familyId: familyId))
        try await trips.add(familyId: familyId, tripId: trip.id, NewTripItem(kind: .stay, title: "Hotel", day: today, costMinor: 30_000, link: nil))
        let item = try first(await trips.items(familyId: familyId))
        try await trips.setDone(item, done: true)
        let doneItems = try await trips.items(familyId: familyId)
        XCTAssertEqual(doneItems.first?.isDone, true)
        try await trips.delete(item)
        try await trips.delete(trip)

        let tasks = user.services.tasks
        try await tasks.add(familyId: familyId, NewFamilyTask(title: "Taxes", description: nil, assigneeId: user.id, dueOn: today))
        let task = try first(await tasks.tasks(familyId: familyId))
        try await tasks.setStatus(task, .doing)
        try await tasks.setAssignee(task, nil)
        try await tasks.addComment(familyId: familyId, taskId: task.id, body: "On it")
        let reloaded = try await tasks.tasks(familyId: familyId)
        XCTAssertEqual(reloaded.first?.status, .doing)
        XCTAssertNil(reloaded.first?.assigneeId)
        let comments = try await tasks.comments(familyId: familyId)
        XCTAssertEqual(comments.count, 1)
        try await tasks.delete(task)
    }

    func testVaultStoresOnlyCiphertext() async throws {
        let user = try await TestUser.make("vault")
        let familyId = try await familyOf(user)
        let vault = user.services.vault
        let bytes = { (n: Int) in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) }

        try await vault.publish(userId: user.id, publicKey: bytes(32), backup: bytes(120))
        let backup = try await vault.backup()
        XCTAssertNotNil(backup)
        let keyId = UUID()
        try await vault.createKey(id: keyId, familyId: familyId, kind: .family, wrapped: bytes(80))
        let keys = try await vault.myKeys(familyId: familyId)
        XCTAssertEqual(keys.map(\.id), [keyId])
        let holders = try await vault.holders(of: keyId)
        XCTAssertEqual(holders, [user.id])

        let itemId = UUID()
        let ciphertext = bytes(64)
        try await vault.addItem(familyId: familyId, id: itemId, keyId: keyId, encryptedMeta: bytes(40), wrappedItemKey: bytes(60), ciphertext: ciphertext)
        let items = try await vault.items(familyId: familyId)
        XCTAssertEqual(items.map(\.id), [itemId])
        let downloaded = try await vault.download(familyId: familyId, itemId: itemId)
        XCTAssertEqual(downloaded, ciphertext)
        try await vault.deleteItem(familyId: familyId, id: itemId)
        let afterDelete = try await vault.items(familyId: familyId)
        XCTAssertTrue(afterDelete.isEmpty)
    }

    func testPrivacyExportAndErasure() async throws {
        let user = try await TestUser.make("privacy")
        let familyId = try await familyOf(user)
        try await user.services.notes.add(familyId: familyId, title: "Mine", body: "x", isPrivate: true)

        let export = try await user.services.privacy.exportData()
        XCTAssertTrue(String(decoding: export, as: UTF8.self).contains("Mine"))
        let plan = try await user.services.privacy.erasurePlan()
        try await user.services.privacy.removeFiles(plan.files)
        try await user.services.privacy.deleteAccount()
        let memberships = try? await user.services.family.memberships()
        XCTAssertTrue(memberships?.isEmpty ?? true)
    }
}
