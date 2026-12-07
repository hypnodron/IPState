import Foundation
import Testing
import IPStateTestSupport
import UserNotifications
import IPStateCore
@testable import IPState

@MainActor
struct NotificationServiceTests {
    private let change = IPChange(oldIP: "203.0.113.10", newIP: "203.0.113.20")

    @Test func aTestAlertJoinsThePermissionRequestAlreadyInProgress() async throws {
        let center = TestNotificationCenter()
        center.status = .notDetermined
        center.pauseAuthorization = true
        let service = NotificationService(center: center)
        let first = Task { await service.requestAuthorizationIfNeeded() }
        defer { first.cancel(); center.resumeAuthorization() }
        try #require(await eventually { center.authorizationWaiting })

        let test = Task {
            await service.sendTest(IPNotificationInfo(ip: "203.0.113.20", family: .ipv4, location: nil))
        }
        defer { test.cancel() }
        try #require(await eventually { service.isSendingTest || !center.requests.isEmpty })
        #expect(center.requests.isEmpty)
        first.cancel()
        center.resumeAuthorization()
        try #require(await taskCompletes(test))
        try #require(await taskCompletes(first))
        #expect(center.authorizationRequests == 1)
        #expect(center.requests.count == 1)
        #expect(service.testState == .sent)
    }

    @Test func anOlderPermissionSnapshotCannotOverrideANewerDenial() async throws {
        let center = TestNotificationCenter()
        center.pauseStatus = true
        let service = NotificationService(center: center)
        let delivery = Task { await service.send(change, location: nil) }
        defer { delivery.cancel(); center.resumeStatus() }
        try #require(await eventually { center.statusWaiting })

        center.status = .denied
        await service.updateAuthorization()
        center.resumeStatus(with: .authorized)
        try #require(await taskCompletes(delivery))
        #expect(service.authorization == .denied)
        #expect(center.requests.isEmpty)
    }

    @Test func aTestInProgressRejectsDuplicatesAndAFailedTestCanBeRetried() async throws {
        let center = TestNotificationCenter()
        center.pauseStatus = true
        let service = NotificationService(center: center)
        let info = IPNotificationInfo(ip: "203.0.113.20", family: .ipv4, location: nil)
        let first = Task { await service.sendTest(info) }
        defer { first.cancel(); center.pauseStatus = false; center.resumeStatus() }
        try #require(await eventually { center.statusWaiting })
        #expect(service.isSendingTest)
        #expect(service.testResult == nil)
        await service.sendTest(IPNotificationInfo(ip: "203.0.113.30", family: .ipv4, location: nil))
        #expect(center.requests.isEmpty)
        center.resumeStatus()
        try #require(await taskCompletes(first))
        #expect(center.requests.count == 1)
        #expect(center.requests.first?.content.body == "203.0.113.20")
        #expect(service.testState == .sent)
        center.deliveryFails = true
        await service.sendTest(info)
        #expect(service.testResult?.contains("Could not send") == true)
        #expect(!service.isSendingTest)
        center.deliveryFails = false
        await service.sendTest(info)
        #expect(service.testState == .sent)
        #expect(center.requests.count == 2)
    }

    @Test func anAuthorizationFailureIsVisibleWithoutSendingAnAlert() async {
        let center = TestNotificationCenter()
        center.status = .notDetermined
        center.authorizationFails = true
        let service = NotificationService(center: center)
        await service.sendTest(IPNotificationInfo(ip: nil, family: .ipv4, location: nil))
        #expect(center.requests.isEmpty)
        #expect(service.errorMessage != nil)
        #expect(service.testResult != nil)
        #expect(!service.isSendingTest)
    }

    @Test func automaticAlertsRespectDeniedPermissionWithoutRequestingItAgain() async {
        let center = TestNotificationCenter()
        center.status = .denied
        let service = NotificationService(center: center)
        await service.send(change, location: nil)
        #expect(service.authorization == .denied)
        #expect(center.requests.isEmpty)
        #expect(center.authorizationRequests == 0)
    }

    @Test func aTestAlertRequestsPermissionAndUsesTheCurrentSnapshot() async {
        let center = TestNotificationCenter()
        center.status = .notDetermined
        let service = NotificationService(center: center)
        let info = IPNotificationInfo(ip: "203.0.113.20", family: .ipv4,
                                      location: IPLocation(countryCode: "NL", city: "Amsterdam"))
        await service.sendTest(info)
        #expect(center.authorizationRequests == 1)
        #expect(center.requests.count == 1)
        #expect(center.requests.first?.content.body == "203.0.113.20")
        #expect(center.requests.first?.content.subtitle.contains("Amsterdam") == true)
        #expect(!service.isSendingTest)
    }

    @Test func aDeliveryFailureIsVisibleAndASuccessfulRetryClearsIt() async {
        let center = TestNotificationCenter()
        center.deliveryFails = true
        let service = NotificationService(center: center)
        await service.send(change, location: nil)
        #expect(service.errorMessage != nil)
        #expect(center.requests.isEmpty)
        center.deliveryFails = false
        await service.send(change, location: nil)
        #expect(service.errorMessage == nil)
        #expect(center.requests.count == 1)
        #expect(center.requests.first?.content.body == "203.0.113.20\nPrevious: 203.0.113.10")
    }

    @Test func cancellingATestAlertDoesNotReportAnUnsentNotificationAsSent() async throws {
        let center = TestNotificationCenter()
        center.status = .notDetermined
        center.pauseStatus = true
        let service = NotificationService(center: center)
        let pending = Task { await service.sendTest(IPNotificationInfo(ip: nil, family: .ipv4, location: nil)) }
        defer { pending.cancel(); center.pauseStatus = false; center.resumeStatus() }
        try #require(await eventually { center.statusWaiting })
        pending.cancel()
        center.resumeStatus()
        try #require(await taskCompletes(pending))
        #expect(center.requests.isEmpty)
        #expect(center.authorizationRequests == 0)
        #expect(service.testResult == nil)
        #expect(!service.isSendingTest)
    }
}
