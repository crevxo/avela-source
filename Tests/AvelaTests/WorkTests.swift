import Testing
@testable import Avela

struct WorkTests {
    let request = "Give anyone with the link commenter access on these 30 docs"
    var doc: Step {
        Step(action: .click, effect: .agree, group: "these 30 docs", item: "One", site: "docs.google.com",
             purpose: "commenter", audience: "anyone with the link", count: 30)
    }

    @Test func thirtyDocs() throws {
        var approvals = Consent.Approvals()
        approvals.begin(request)
        let job = try #require(Consent.Job(doc, effect: .agree, app: "Safari"))
        #expect(job.question == "Let anyone with the link comment on these 30 docs?")
        for i in 1...30 {
            if i == 10 { approvals.begin("do the rest") }
            for target in ["Anyone with the link", "Viewer", "Commenter", "Done"] {
                #expect(approvals.allow(job, item: "Doc \(i)", target: target) == true)
            }
        }
        #expect(approvals.allow(job, item: "Doc 31", target: "Done") == false)
        #expect(approvals.allow(job, item: "Doc 1", target: "Editor") == false)
        var editor = doc
        editor.purpose = "editor"
        let upgrade = try #require(Consent.Job(editor, effect: .agree, app: "Safari"))
        #expect(approvals.allow(upgrade, item: "Doc 1", target: "Done") == false)
        let other = try #require(Consent.Job(doc, effect: .agree, app: "Chrome"))
        #expect(approvals.allow(other, item: "Doc 1", target: "Done") == false)
        #expect(Consent.Job(doc, effect: .agree, app: "Safari", host: "other.com") == nil)
        #expect(Consent.Job(doc, effect: .pay, app: "Safari") == nil)
    }

    @Test func linkSharingNeedsTheWholeRequest() throws {
        let job = try #require(Consent.Job(doc, effect: .agree, app: "Safari"))
        for words in ["Don’t " + request, request + " if I agree", "Give Ana commenter access on these 30 docs and copy the link",
                      "Give anyone with the link commenter access on these 29 docs",
                      "Give anyone with the link commenter access on 30 photos"] {
            var approvals = Consent.Approvals()
            approvals.begin(words)
            let answer1 = approvals.allow(job, item: "Budget", target: "Commenter")
            #expect(!answer1)
        }
        var approvals = Consent.Approvals()
        approvals.begin(request)
        let answer2 = approvals.allow(job, item: "Budget", target: "Commenter and editor", document: "/a")
        #expect(!answer2)
        let answer3 = approvals.allow(job, item: "Budget", target: "Done", document: "/a")
        #expect(answer3)
        let answer4 = approvals.allow(job, item: "Plan", target: "Done", document: "/a")
        #expect(!answer4)
        let answer5 = approvals.allow(job, item: "Budget", target: "Done", document: "/a")
        #expect(!answer5)
    }

    @Test func linkAccessStaysWithTheNamedDocument() throws {
        var step = doc
        step.count = 1
        step.group = "Budget doc"
        step.item = step.group
        let job = try #require(Consent.Job(step, effect: .agree, app: "Safari"))
        #expect(job.requested("Give anyone with the link commenter access on Budget doc"))
        #expect(!job.requested("Give anyone with the link commenter access on Diary doc"))
    }

    @Test func oneDocAndThirtyMore() throws {
        let args: [String: Any] = [
            "action": "click", "control": 1, "effect": "agree", "group": "these 31 docs", "count": 31,
            "purpose": "commenter", "site": "docs.google.com", "item": "Budget", "audience": "anyone with the link"
        ]
        let step = try #require(try Steps.parse(["steps": [args]]).first)
        let job = try #require(Consent.Job(step, effect: .agree, app: "Safari"))
        var approvals = Consent.Approvals()
        approvals.begin("Give commenter access to anyone with the link on this Google Doc, and do the same for about 30 other docs.")
        #expect(approvals.allow(job, item: "Budget", target: "Viewer", document: "/a") == true)
        #expect(approvals.allow(job, item: "Budget", target: "Done", document: "/b") == false)
        #expect(approvals.allow(job, item: "Plan", target: "Done", document: "/b") == true)
    }

    @Test func onlyTheRequestOrAnAnswer() throws {
        var approvals = Consent.Approvals(), step = doc
        step.yes = request
        let job = try #require(Consent.Job(step, effect: .agree, app: "Safari"))
        approvals.begin("Read the page")
        #expect(approvals.allow(job, item: "One", target: request) == false)
        #expect(approvals.allow(job, item: "One", target: "Viewer", yes: true) == true)
        approvals.begin("keep going")
        #expect(approvals.allow(job, item: "Two", target: "Commenter") == true)
        approvals.refuse()
        approvals.begin("keep going")
        #expect(approvals.allow(job, item: "Two", target: "Done") == false)
        approvals.begin(request)
        #expect(approvals.allow(job, item: "One", target: "Viewer") == true)
        approvals.begin("Look up a restaurant")
        #expect(approvals.allow(job, item: "Two", target: "Viewer") == false)
        step.effect = .pay
        #expect(Consent.Job(step, effect: .pay, app: "Safari") == nil)
    }

    @Test func namedPeopleAndItems() throws {
        var step = doc, approvals = Consent.Approvals()
        step.audience = "Ana"
        step.group = "Budget and Plan"
        step.count = 2
        let job = try #require(Consent.Job(step, effect: .agree, app: "Safari"))
        approvals.begin("Give Ana commenter access on Budget and Plan")
        #expect(approvals.allow(job, item: "Budget", target: "Viewer") == true)
        #expect(approvals.allow(job, item: "Plan", target: "Anyone with the link") == false)
        #expect(approvals.allow(job, item: "Diary", target: "Done") == false)
        step.audience = "anyone with the link"
        let wider = try #require(Consent.Job(step, effect: .agree, app: "Safari"))
        #expect(approvals.allow(wider, item: "Plan", target: "Done") == false)
    }

    @Test func deletesAndMessages() throws {
        var approvals = Consent.Approvals()
        var step = Step(action: .press, effect: .delete, group: "three files", item: "a", site: "Finder", purpose: "delete", count: 3)
        let job = try #require(Consent.Job(step, effect: .delete, app: "Finder"))
        approvals.begin("Delete two files")
        #expect(approvals.allow(job, item: "a", target: "Delete") == false)
        approvals.begin("Delete three files")
        #expect(approvals.allow(job, item: "a", target: "Delete all") == false)
        for item in ["a", "b", "c"] { #expect(approvals.allow(job, item: item, target: "Delete") == true) }
        #expect(approvals.allow(job, item: "d", target: "Delete") == false)
        #expect(approvals.allow(job, item: "a", target: "Delete") == false)
        step = Step(action: .press, effect: .send, group: "Mom and Dad", item: "Mom", site: "Messages", purpose: "I'm home", count: 2)
        let send = try #require(Consent.Job(step, effect: .send, app: "Messages"))
        approvals.begin("Text Mom and Dad that I'm home")
        #expect(approvals.allow(send, item: "Mom", target: "Send") == true)
        #expect(approvals.allow(send, item: "Sam", target: "Send") == false)
        #expect(approvals.allow(send, item: "Dad", target: "Send to Sam") == false)
        step.purpose = "Something else"
        let changed = try #require(Consent.Job(step, effect: .send, app: "Messages"))
        #expect(approvals.allow(changed, item: "Dad", target: "Send") == false)
        #expect(approvals.allow(send, item: "Dad", target: "Send") == true)
    }

    @Test func historyOutlivesWork() {
        var history = Recent()
        for i in 1...10 {
            history.begin("Request \(i)")
            history.finish("Answered", answer: String(repeating: "A", count: 5000))
        }
        history.begin(request)
        history.progress = "Done 12, 18 left"
        history.ran(doc)
        history.finish("Stopped")
        history.begin("Do the rest")
        history.finish("Answered", answer: "Finished the rest")
        #expect(history.context.contains(request))
        #expect(history.context.contains("Done 12, 18 left"))
        #expect(history.context.contains("Stopped"))
        #expect(history.context.contains("Finished the rest"))
        #expect(!history.context.contains("Request 2"))
        #expect(history.context.count < 7000)
    }

    @Test func repeatingAndRecovering() {
        var stalls = Stalls()
        for i in 1...16 {
            let result = stalls.observe([Step(action: .press, text: "return")], look: 1)
            #expect(result == (i == 8 ? .retry : i == 16 ? .stop : .proceed))
        }
        stalls = Stalls()
        for i in 1...8 {
            let result = stalls.observe([Step(action: .press, text: i % 2 == 0 ? "esc" : "return")], look: i % 2)
            #expect(result == (i == 8 ? .retry : .proceed))
        }
        for i in 1...120 {
            var step = doc
            step.item = "Doc \(i)"
            #expect(stalls.observe([step], look: 1) == .proceed)
        }
        for i in 1...30 {
            #expect(stalls.observe([Step(action: .wait)], look: i) == .proceed)
        }
        for _ in 1...30 { #expect(stalls.observe([doc], look: 0, waiting: true) == .proceed) }
    }
}
