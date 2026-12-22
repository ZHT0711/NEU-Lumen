@MainActor enum Check {
    static var failures = [String]()
    static func that(_ value: Bool, _ message: String) { if !value { failures.append(message) } }
}

extension Site {
    @MainActor static func exercise(_ entries: [CampusEntranceMapPlace]) async {
        let a = entries[0], b = entries[1], c = entries[2]
        let shared = [entries[3].id, entries[4].id]
        for action in ["unchanged", "menu", "gate", "ABA", "panorama", "all", "dialog", "campus", "cancel", "leave"] {
            let page = Site(entries)
            page.gate(b)
            page.request(b)
            let walk = page.walk()
            let job = Task { await walk() }
            await page.pause.started()
            Calls.opened = []
            switch action {
            case "menu": page.menu(page.buildings.first { $0.building.id == b.building.id }!)
            case "gate": page.gate(c)
            case "ABA": page.gate(c); page.gate(b)
            case "panorama": page.panorama(); page.pick([b.id])
            case "all": page.allDoors(); page.pick([b.id])
            case "dialog": page.pick(shared)
            case "campus": page.pick(shared); page.change(.hunnan)
            case "cancel": job.cancel()
            case "leave": page.leave()
            default: break
            }
            if action == "menu" { Check.that(page.selected == b.id, "same building changed B to its first gate") }
            if action == "dialog" { Check.that(page.sharedBuildings.map(\.id) == shared, "lost building choices") }
            if action == "campus" { Check.that(page.sharedBuildings.isEmpty && page.selected == nil, "campus reset") }
            let unchanged = action == "unchanged" || action == "menu"
            if action != "cancel" { Check.that(page.disabled == unchanged, action + " left wrong button state") }
            page.pause.resume(); await job.value
            Check.that(Calls.opened == (unchanged ? [b.id] : []), action + " opened " + String(describing: Calls.opened))
            Check.that(!page.disabled, action + " retained pending walk")
            if action == "dialog" { page.confirm(entries[4]); Check.that(page.selected == entries[4].id, "lost confirmation") }
        }
        let page = Site(entries)
        page.gate(b); page.request(b)
        let first = page.walk()
        let old = Task { await first() }
        await page.pause.started()
        page.gate(a); page.gate(b); page.request(b)
        let second = page.walk()
        let fresh = Task { await second() }
        await page.pause.started(2)
        Calls.opened = []
        page.pause.resume(); await old.value
        Check.that(Calls.opened.isEmpty && page.disabled, "old B completion consumed new B request")
        page.pause.resume(); await fresh.value
        Check.that(Calls.opened == [b.id] && !page.disabled, "expected exactly one new walk")
        page.gate(c); page.request(b)
        Check.that(!page.disabled, "retained B button scheduled a walk to C")
        page.panorama(); page.request(b)
        Check.that(!page.disabled, "retained B button stranded a request with no selection")
        page.gate(b); page.pick(shared); page.request(b)
        Check.that(!page.disabled, "retained B button scheduled a walk behind the dialog")
        page.confirm(entries[4]); page.menu(a)
        Check.that(page.selected == a.id, "different building should use its first gate")
    }
}

extension MapPage {
    func edit(_ term: String) { search.text = term; searchBar(search, textDidChange: term) }
    func publish(_ item: Item) {
        store.places = [CampusMapPlace(item: item)]; store.loading = false
        refreshAnnotations(store.places); renderResults()
    }
    func exercise(_ entries: [CampusEntranceMapPlace]) async {
        entrances = entries
        navigationItem.title = campus.title
        account = environment.session.requestEpoch
        bindSwitch()
        let b = entries[1]
        edit("理学院")
        results.row(b.title)!.action!()
        let prior = annotations[b.id]!
        Check.that(!detail.isHidden, "selection missing before late result")
        publish(Item("旧地点"))
        Check.that(!detail.isHidden && detail.row(b.title) != nil, "remote update lost selected B")
        Check.that((map.selectedAnnotations.first as? CampusMapAnnotation)?.id == b.id, "remote update deselected pin")
        Check.that(annotations[b.id] === prior, "unrelated result detached the selected pin")
        map.selectedAnnotations = []
        mapView(map, didDeselect: MKAnnotationView(annotation: annotations[b.id]))
        publish(Item("另一个地点"))
        Check.that(detail.isHidden && map.selectedAnnotations.isEmpty, "remote update undid explicit deselection")
        publish(Item("旧地点"))
        results.row(b.title)!.action!()
        let oldDoor = detail.row(b.title)!, oldEntry = detail.row("在 3D 校园查看此入口")!
        let oldWalk = results.row("步行导航 · 旧地点")!, oldLink = results.row("地点网站")!
        Calls.opened = []
        campusSwitch.onSelect?(1)
        await projection.pause.started()
        Check.that(navigationItem.title == Campus.hunnan.title && address.text == Campus.hunnan.address, "campus title/address mismatch")
        Check.that(detail.isHidden && results.row("步行导航 · 旧地点") == nil && annotations[b.id] == nil, "old actions remain during resolution")
        oldDoor.action?(); oldEntry.action?(); oldWalk.action?(); oldLink.action?()
        Check.that(Calls.opened.isEmpty, "retained old actions fired: " + String(describing: Calls.opened))
        projection.pause.resume(); await searchTask?.value
        Check.that(store.searches == ["浑南校区理学院"], "incorrect search target")
        let south = entries.last!
        results.row(south.title)!.action!()
        mapView(map, didSelect: MKAnnotationView(annotation: prior))
        mapView(map, didDeselect: MKAnnotationView(annotation: prior))
        Check.that(detail.row(south.title) != nil, "late selection callback replaced new gate")
        publish(Item("新地点"))
        let current = results.row("步行导航 · 新地点")!
        Calls.opened = []
        current.action?()
        Check.that(Calls.opened == ["新地点"], "live result action failed")
        edit("食堂")
        current.action?()
        Check.that(detail.isHidden && results.row("步行导航 · 新地点") == nil && Calls.opened == ["新地点"], "editing retained stale result")
        Check.that(store.searches.count == 1, "editing should not submit a search")
    }

    func delayedUpdates(_ entries: [CampusEntranceMapPlace]) async {
        entrances = entries
        initialCampus = nil
        navigationItem.title = "校园地图"
        bindSwitch(); observe()
        await projection.pause.started()
        let original = searchTask!
        campusSwitch.onSelect?(1)
        await projection.pause.started(2)
        let second = searchTask!
        campusSwitch.onSelect?(0)
        await projection.pause.started(3)
        projection.pause.resume(); await original.value
        projection.pause.resume(); await second.value
        Check.that(store.searches.isEmpty && navigationItem.title == "校园地图", "stale campus resolver submitted a search")
        projection.pause.resume(); await searchTask?.value
        Check.that(store.searches == ["南湖校区"], "campus ABA lost the current query")
        let b = entries[1]
        results.row(b.title)!.action!()
        store.places = [CampusMapPlace(item: Item("晚到地点"))]
        store.loading = false
        while results.row("步行导航 · 晚到地点") == nil { await Task.yield() }
        Check.that(detail.row(b.title) != nil, "observation lost B")
        let door = detail.row(b.title)!, point = results.row("步行导航 · 晚到地点")!
        Calls.opened = []
        door.action?(); point.action?()
        Check.that(Calls.opened == [b.id, "晚到地点"], "current buttons did not navigate")
        Calls.opened = []
        environment.session.requestEpoch = UUID()
        door.action?(); point.action?()
        Check.that(Calls.opened.isEmpty, "stale action before observation")
        await projection.pause.started()
        Check.that(detail.isHidden && results.row("晚到地点") == nil && map.selectedAnnotations.isEmpty,
                   "old selection or results after account reset")
        let beforeEdit = searchTask!
        edit("理学院")
        projection.pause.resume(); await beforeEdit.value
        Check.that(store.searches.count == 1 && !store.loading, "editing let an unsubmitted query start")
        searchBarSearchButtonClicked(search)
        await projection.pause.started()
        let beforeDeactivate = searchTask!
        setActive(false)
        projection.pause.resume(); await beforeDeactivate.value
        Check.that(store.searches.count == 1 && beforeDeactivate.isCancelled, "inactive page submitted a search")
    }
}

@main @MainActor struct SelectionTests {
    static func main() async {
        let entries = [CampusEntranceMapPlace("理学院", "A"), CampusEntranceMapPlace("理学院", "B"),
                       CampusEntranceMapPlace("理学院", "C"), CampusEntranceMapPlace("化学A", "A"),
                       CampusEntranceMapPlace("化学B", "A"), CampusEntranceMapPlace("理学院", "B", campus: "south")]
        await Site.exercise(entries)
        await MapPage().exercise(entries)
        await MapPage().delayedUpdates(entries)
        for failure in Check.failures { print("FAIL", failure) }
        if !Check.failures.isEmpty { exit(1) }
        print("PASS map selection, campus changes, deferred results and walking cancellation")
    }
}
