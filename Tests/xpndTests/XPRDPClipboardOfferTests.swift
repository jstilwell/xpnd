import Foundation
import Testing
import xpndRDP

/// A file offer against a stand-in channel: its completion must wait for the server's Format List Response.
@MainActor struct XPRDPClipboardOfferTests {
    private let files = [URL(fileURLWithPath: "/tmp/a.txt")]

    /// Written and read on main only: the completions run there.
    private final class Answers: @unchecked Sendable {
        var all: [Bool] = []
    }

    /// What was queued on the main queue so far has run; completions arrive through it.
    private func settled() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    /// A clipboard in sync with a server that has answered its first list.
    private func inSync(_ body: (XPRDPClipboard) async -> Void) async {
        let c = XPRDPClipboard()
        // Only the timeout tests should time out: the parallel suite can hold the main queue for seconds.
        c.offerTimeout = 60
        c.attachTestChannel()
        c.testServerReady()
        c.testServerAnswersFormatList(true)
        await body(c)
        c.detachTestChannel()
    }

    private func offer(_ c: XPRDPClipboard, _ urls: [URL]? = nil) -> Answers {
        let answers = Answers()
        c.offerFileURLs(urls ?? files) { answers.all.append($0) }
        return answers
    }

    /// Windows copied twice before its first reply landed: the Mac must end up with the second copy, not the first.
    @Test func onlyTheNewestServerTextReachesTheMac() async {
        await inSync { c in
            let pb = NSPasteboard(name: .init("xpnd-test-\(UUID())"))
            defer { pb.releaseGlobally() }
            c.pasteboard = pb
            c.testServerSendsTextFormatList()
            c.testServerSendsTextFormatList()
            c.testServerReplies(withText: "first")
            c.testServerReplies(withText: "second")
            await settled()
            #expect(pb.string(forType: .string) == "second")
        }
    }

    /// Copied on the Mac while Windows' text was on its way: the late reply mustn't replace it.
    @Test func aMacCopyWinsOverALateServerReply() async {
        await inSync { c in
            let pb = NSPasteboard(name: .init("xpnd-test-\(UUID())"))
            defer { pb.releaseGlobally() }
            c.pasteboard = pb
            c.testServerSendsTextFormatList()
            c.offerText("copied on the Mac", fileURIList: nil)
            c.testServerReplies(withText: "from Windows")
            await settled()
            #expect(pb.string(forType: .string) == nil)

            c.testServerSendsTextFormatList()
            c.testServerReplies(withText: "copied in Windows")
            await settled()
            #expect(pb.string(forType: .string) == "copied in Windows")
        }
    }

    /// An expansion's paste puts the old contents back under a new change count, so the poll offers them again.
    @Test func theSameOfferIsNotAnnouncedTwice() async {
        await inSync { c in
            c.offerText("copied on the Mac", fileURIList: nil)
            let sent = c.testListsOnWire
            c.offerText("copied on the Mac", fileURIList: nil)
            #expect(c.testListsOnWire == sent)
            c.offerText("something else", fileURIList: nil)
            #expect(c.testListsOnWire == sent + 1)
        }
    }

    @Test func theSameOfferGoesOutAgainOnceWindowsHasCopiedSomething() async {
        await inSync { c in
            c.offerText("copied on the Mac", fileURIList: nil)
            let sent = c.testListsOnWire
            c.testServerSendsFormatList()
            c.offerText("copied on the Mac", fileURIList: nil)
            #expect(c.testListsOnWire == sent + 1)
        }
    }

    /// Locked files stay readable after sync is turned off, so a server that locks them could go on reading.
    @Test func aServerCantLockTheMacsFiles() async {
        await inSync { c in #expect(!c.testServerMayLock) }
    }

    /// A reconnect's MonitorReady announces what's on offer: once Windows has copied, that's nothing of the Mac's.
    @Test func aReconnectDoesNotAnnounceWhatWindowsReplaced() async {
        await inSync { c in
            offer(c).all.removeAll()
            #expect(c.lastAnnouncedFormats == .files)
            c.testServerSendsFormatList()
            #expect(c.lastAnnouncedFormats.isEmpty)
            c.detachTestChannel()
            c.attachTestChannel()
            c.testServerReady()
            #expect(c.lastAnnouncedFormats.isEmpty)
        }
    }

    /// Announced back, the text Windows gave the Mac would replace the richer copy Windows still holds.
    @Test func textThatCameFromWindowsIsNotOfferedBack() async {
        await inSync { c in
            c.testServerSendsFormatList()
            c.testServerWroteText("cells from Excel")
            let sent = c.testListsOnWire
            c.offerText("cells from Excel", fileURIList: nil)
            #expect(c.testListsOnWire == sent)
            c.offerText("typed on the Mac", fileURIList: nil)
            #expect(c.testListsOnWire == sent + 1)
        }
    }

    @Test func noChannelIsRefusedAtOnce() async {
        let c = XPRDPClipboard()
        let answers = offer(c)
        await settled()
        #expect(answers.all == [false])
        #expect(c.lastAnnouncedFormats.isEmpty)
    }

    @Test func aChannelNotYetInSyncIsRefusedAtOnceAndNothingGoesOut() async {
        let c = XPRDPClipboard()
        c.attachTestChannel()
        let answers = offer(c)
        await settled()
        #expect(answers.all == [false])
        #expect(c.testListsOnWire == 0)
        #expect(c.lastAnnouncedFormats.isEmpty) // nothing left for MonitorReady to announce either
        c.detachTestChannel()
    }

    @Test func syncSwitchedOffIsRefusedAtOnce() async {
        await inSync { c in
            c.enabled = false
            let answers = offer(c)
            await settled()
            #expect(answers.all == [false])
        }
    }

    @Test func noFilesIsRefused() async {
        await inSync { c in
            let answers = offer(c, [URL(string: "https://example.com/x")!])
            await settled()
            #expect(answers.all == [false])
        }
    }

    @Test func acceptanceWaitsForTheServersResponse() async {
        await inSync { c in
            let before = c.testListsOnWire
            let answers = offer(c)
            await settled()
            #expect(answers.all.isEmpty)
            #expect(c.testListsOnWire == before + 1)
            #expect(c.lastAnnouncedFormats == .files)
            c.testServerAnswersFormatList(true)
            await settled()
            #expect(answers.all == [true])
        }
    }

    @Test func aFailureResponseIsARefusal() async {
        await inSync { c in
            let answers = offer(c)
            c.testServerAnswersFormatList(false)
            await settled()
            #expect(answers.all == [false])
        }
    }

    @Test func noResponseTimesOutOnce() async {
        await inSync { c in
            // Long enough that another suite holding the main thread for a moment can't use it up before the first check.
            c.offerTimeout = 0.3
            let answers = offer(c)
            await settled()
            #expect(answers.all.isEmpty)
            try? await Task.sleep(for: .milliseconds(600))
            #expect(answers.all == [false])
            c.testServerAnswersFormatList(true) // late
            await settled()
            #expect(answers.all == [false])
        }
    }

    @Test func aTimeoutOfAnOlderOfferLeavesTheNewerOneAlone() async {
        await inSync { c in
            c.offerTimeout = 0.02
            let older = offer(c)
            c.offerTimeout = 10
            let newer = offer(c)
            try? await Task.sleep(for: .milliseconds(100))
            #expect(older.all == [false])
            #expect(newer.all.isEmpty)
            c.testServerAnswersFormatList(true)
            c.testServerAnswersFormatList(true)
            await settled()
            #expect(newer.all == [true])
        }
    }

    @Test func theSessionEndingIsARefusal() async {
        let c = XPRDPClipboard()
        c.attachTestChannel()
        c.testServerReady()
        c.testServerAnswersFormatList(true)
        let answers = offer(c)
        c.detachTestChannel()
        await settled()
        #expect(answers.all == [false])
    }

    @Test func anEarlierListsResponseIsNotTheOffers() async {
        await inSync { c in
            c.offerText("copied just before the drop", fileURIList: nil)
            let answers = offer(c)
            c.testServerAnswersFormatList(true) // the text's
            await settled()
            #expect(answers.all.isEmpty)
            c.testServerAnswersFormatList(true)
            await settled()
            #expect(answers.all == [true])
        }
    }

    @Test func theFirstListStillUnansweredCountsToo() async {
        let c = XPRDPClipboard()
        c.offerTimeout = 60 // as in `inSync`
        c.attachTestChannel()
        c.testServerReady() // its empty first list is answered like any other
        let answers = offer(c)
        c.testServerAnswersFormatList(true)
        await settled()
        #expect(answers.all.isEmpty)
        c.testServerAnswersFormatList(true)
        await settled()
        #expect(answers.all == [true])
        c.detachTestChannel()
    }

    /// FreeRDP sends empty lists too, so Windows answers them: that answer isn't the next offer's.
    @Test func anEmptyListsAnswerIsNotTheNextOffers() async {
        await inSync { c in
            c.offerText("copied on the Mac", fileURIList: nil)
            c.offerText(nil, fileURIList: nil) // a concealed copy withdraws it
            let answers = offer(c)
            c.testServerAnswersFormatList(true)
            c.testServerAnswersFormatList(true)
            await settled()
            #expect(answers.all.isEmpty)
            c.testServerAnswersFormatList(true)
            await settled()
            #expect(answers.all == [true])
        }
    }

    /// An empty list empties Windows' clipboard, so it only ever withdraws the Mac's own offer.
    @Test func aConcealedCopyLeavesWhatWindowsCopiedAlone() async {
        await inSync { c in
            c.testServerSendsFormatList()
            let sent = c.testListsOnWire
            c.offerText(nil, fileURIList: nil)
            #expect(c.testListsOnWire == sent)
            c.offerText("copied on the Mac", fileURIList: nil)
            c.offerText(nil, fileURIList: nil)
            #expect(c.testListsOnWire == sent + 2)
        }
    }

    @Test func turningSyncOffLeavesWhatWindowsCopiedAlone() async {
        await inSync { c in
            c.testServerSendsFormatList()
            let sent = c.testListsOnWire
            c.enabled = false
            #expect(c.testListsOnWire == sent)
            c.enabled = true
            c.offerText("copied on the Mac", fileURIList: nil)
            c.enabled = false
            #expect(c.testListsOnWire == sent + 2)
        }
    }

    /// Windows gave the Mac "a", the Mac then copied "b" and "a" again: Windows holds "b" and must hear about "a".
    @Test func textFromWindowsIsOfferedOnceTheMacReplacedIt() async {
        await inSync { c in
            c.testServerSendsFormatList()
            c.testServerWroteText("a")
            c.offerText("b", fileURIList: nil)
            let sent = c.testListsOnWire
            c.offerText("a", fileURIList: nil)
            #expect(c.testListsOnWire == sent + 1)
        }
    }

    /// Half of a surrogate pair has no UTF-8 form; reading it as a C string gave NULL and crashed.
    @Test func textWithoutAUTF8FormIsNotACrash() async {
        await inSync { c in
            let half = NSString(characters: [0xD800], length: 1)
            c.perform(#selector(XPRDPClipboard.offerText(_:fileURIList:)), with: half, with: nil)
        }
    }

    @Test func aNewerOfferSupersedesAndCountsTheOlderListsResponse() async {
        await inSync { c in
            let older = offer(c)
            let newer = offer(c)
            await settled()
            #expect(older.all == [false])
            #expect(newer.all.isEmpty)
            c.testServerAnswersFormatList(true) // the older offer's
            await settled()
            #expect(newer.all.isEmpty)
            c.testServerAnswersFormatList(true)
            await settled()
            #expect(older.all == [false])
            #expect(newer.all == [true])
        }
    }

    @Test func aRefusedNewerOfferStillEndsTheOlderOne() async {
        await inSync { c in
            let older = offer(c)
            let newer = offer(c, [])
            await settled()
            #expect(older.all == [false])
            #expect(newer.all == [false])
        }
    }

    @Test func thePasteboardChangingMeanwhileIsARefusal() async {
        await inSync { c in
            let answers = offer(c)
            c.offerText("newer", fileURIList: nil)
            await settled()
            #expect(answers.all == [false])
        }
    }

    @Test func syncSwitchedOffMeanwhileIsARefusal() async {
        await inSync { c in
            let answers = offer(c)
            c.enabled = false
            await settled()
            #expect(answers.all == [false])
        }
    }

    @Test func theServersClipboardReplacingTheOfferIsARefusal() async {
        await inSync { c in
            let answers = offer(c)
            c.testServerSendsFormatList()
            await settled()
            #expect(answers.all == [false])
        }
    }

    @Test func theCompletionRunsOnTheMainQueue() async {
        await inSync { c in
            let answers = offer(c)
            nonisolated(unsafe) let channel = c
            await withCheckedContinuation { done in
                DispatchQueue.global().async {
                    channel.testServerAnswersFormatList(true) // as the channel's thread does
                    done.resume()
                }
            }
            await settled()
            #expect(answers.all == [true])
        }
    }
}
