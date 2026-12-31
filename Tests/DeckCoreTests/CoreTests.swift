import XCTest
@testable import DeckCore

final class CoreTests: XCTestCase {
    func testTrackpadOnlySendsWheelDetentsAfterEnoughMotion() {
        var wheel = WheelAccumulator()
        for event in 0..<39 {
            XCTAssertEqual(wheel.steps(for: 1, precise: true, at: Double(event) / 60), 0)
        }
        XCTAssertEqual(wheel.steps(for: 1.1, precise: true, at: 39.0 / 60), 1)
        XCTAssertEqual(wheel.steps(for: -80, precise: true, at: 40.0 / 60), -2)
        XCTAssertEqual(wheel.steps(for: 1, precise: false, at: 41.0 / 60), 1)
    }

    func testTrackpadDoesNotCarryMotionAcrossGesturesOrSendAnUnboundedBurst() {
        var wheel = WheelAccumulator()
        XCTAssertEqual(wheel.steps(for: 30, precise: true, at: 1), 0)
        XCTAssertEqual(wheel.steps(for: 12, precise: true, at: 1.1, begins: true), 0)
        XCTAssertEqual(wheel.steps(for: 35, precise: true, at: 2), 0)
        XCTAssertEqual(wheel.steps(for: .greatestFiniteMagnitude, precise: true, at: 2.01), 6)
        XCTAssertEqual(wheel.steps(for: .infinity, precise: true, at: 2.02), 0)
        XCTAssertEqual(wheel.steps(for: 1, precise: true, at: 2.03), 0)
    }
    func testActivitySeparatesIdleFromUnavailableAndResetsAcrossConnections() {
        var meter=ActivitySampler()
        let desktop=ActivitySource.desktop(1),terminal=ActivitySource.terminal(UUID(),1)
        XCTAssertNil(meter.sample(source:desktop,total:8192,at:10))
        let burst=meter.sample(source:desktop,total:8192+32768,at:12)
        XCTAssertEqual(burst?.perSecond,16384);XCTAssertEqual(burst?.segments,3)
        XCTAssertEqual(meter.sample(source:desktop,total:40960,at:13)?.segments,0)
        XCTAssertNil(meter.sample(source:.desktop(2),total:110000,at:14))
        XCTAssertNil(meter.sample(source:terminal,total:1000,at:15))
        XCTAssertEqual(meter.sample(source:terminal,total:1050,at:16)?.segments,5)
        XCTAssertNil(meter.sample(source:terminal,total:1051,at:45))
        XCTAssertNil(meter.sample(source:terminal,total:1,at:46))
        XCTAssertNil(meter.sample(source:nil,total:nil,at:47))
        XCTAssertNil(meter.sample(source:terminal,total:99,at:48))
    }
    func testDuplicateKeepsServerVerificationButGetsIndependentIdentity() {
        var source=Profile(host:"localhost",sshHost:"localhost",hostKeyAlias:"localhost")
        source.autoConnect=true;source.tintHex="7AC8FF";source.autoTintHex="FF7700"
        let copy=source.duplicated()
        XCTAssertNotEqual(copy.id,source.id);XCTAssertTrue(copy.hasSameSSHConnection(as:source))
        XCTAssertFalse(copy.autoConnect);XCTAssertNil(copy.tintHex);XCTAssertNil(copy.autoTintHex)
    }
    func testChangedSSHServerDropsOnlyAnInheritedHostKeyAlias() {
        let source=Profile(sshHost:"localhost",hostKeyAlias:"localhost")
        var host=source;host.sshHost="127.0.0.1";host.clearInheritedHostKeyAlias(from:source)
        XCTAssertTrue(host.hostKeyAlias.isEmpty)
        var port=source;port.sshPort=2222;port.clearInheritedHostKeyAlias(from:source)
        XCTAssertTrue(port.hostKeyAlias.isEmpty)
        var user=source;user.sshUser="user";user.clearInheritedHostKeyAlias(from:source)
        XCTAssertEqual(user.hostKeyAlias,source.hostKeyAlias)
        var explicit=source;explicit.sshHost="127.0.0.1";explicit.clearInheritedHostKeyAlias(from:source,explicitlySet:true)
        XCTAssertEqual(explicit.hostKeyAlias,source.hostKeyAlias)
    }
    func testPresentationAndAutoConnectEditsPreserveTransportIdentity() {
        let source=Profile(host:"localhost",sshHost:"localhost")
        var edited=source;edited.name="Renamed";edited.group="Group";edited.autoConnect=true;edited.tintHex="7AC8FF";edited.surfaceMode="terminal";edited.quality="text"
        XCTAssertTrue(edited.hasSameSSHConnection(as:source));XCTAssertTrue(edited.hasSameVNCConnection(as:source))
        edited.sshPort=2222
        XCTAssertFalse(edited.hasSameSSHConnection(as:source));XCTAssertFalse(edited.hasSameVNCConnection(as:source))
        var screen=source;screen.sessionManager=true;screen.display=":1"
        var next=screen;next.display=":2"
        XCTAssertFalse(next.hasSameVNCConnection(as:screen));XCTAssertTrue(next.hasSameSSHConnection(as:screen))
    }
    func testArchiveRoundtripAndInvalidReferences() throws {
        let a=Profile(host:"localhost"),b=Profile(host:"",sshHost:"localhost")
        var w=WorkspacePreset(name:"Test",profiles:[b.id,a.id]);w.focused=b.id;w.gridMode=3
        let archive=ConnectionArchive(profiles:[a,b],workspaces:[w]);try archive.validate()
        let data=try JSONEncoder().encode(archive)
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("password"))
        let restored=try JSONDecoder().decode(ConnectionArchive.self,from:data)
        XCTAssertEqual(restored.workspaces[0].profiles,[b.id,a.id]);XCTAssertEqual(restored.workspaces[0].gridMode,3)
        var invalid=archive;invalid.workspaces[0].profiles.append(UUID());XCTAssertThrowsError(try invalid.validate())
        invalid=archive;invalid.version=999;XCTAssertThrowsError(try invalid.validate())
        invalid=archive;invalid.profiles.append(a);XCTAssertThrowsError(try invalid.validate())
    }
    func testTerminalAndSplitSelectionSurviveProfileRoundtrip() throws {
        var profile = Profile(host: "desktop.example", sshHost: "gateway.example")
        XCTAssertEqual(profile.preferredSurface, .desktop)
        for mode in [ViewMode.terminal, .split, .desktop] {
            profile.surfaceMode = mode.rawValue
            let restored = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(profile))
            XCTAssertEqual(restored.preferredSurface, mode)
        }
    }

    func testSavedSurfaceFallsBackWhenEndpointCapabilitiesChange() {
        var profile = Profile(sshHost: "gateway.example")
        for value in ["overview", "desktop", "unknown", "split"] {
            profile.surfaceMode = value
            XCTAssertEqual(profile.preferredSurface, .terminal)
        }
        profile.host = "desktop.example"
        profile.sshHost = ""
        profile.surfaceMode = "terminal"
        XCTAssertEqual(profile.preferredSurface, .desktop)
    }

    func testEndpointCapabilitiesAndModes() throws {
        XCTAssertThrowsError(try Profile().validate())
        var ssh=Profile(host:"",sshHost:"localhost");ssh.port=0
        XCTAssertNoThrow(try ssh.validate());XCTAssertFalse(ssh.hasVNC)
        XCTAssertTrue(ssh.supports(.terminal));XCTAssertFalse(ssh.supports(.desktop));XCTAssertFalse(ssh.supports(.split))
        var vnc=Profile(host:"localhost");vnc.sshPort=0
        XCTAssertNoThrow(try vnc.validate());XCTAssertTrue(vnc.supports(.desktop));XCTAssertFalse(vnc.supports(.terminal))
        var managed=ssh;managed.sessionManager=true
        XCTAssertTrue(managed.supports(.split));XCTAssertNoThrow(try managed.validate())
        managed.sshHost="";XCTAssertThrowsError(try managed.validate())
    }
    func testReorderingFilteredConnectionsPreservesHiddenPositions() {
        let a=UUID(),b=UUID(),c=UUID(),d=UUID()
        XCTAssertEqual(ConnectionOrder.reorder([a,b,c,d],using:[c,a]),[c,b,a,d])
        XCTAssertEqual(ConnectionOrder.reorder([a,b,c,d],using:[c,c,a,UUID()]),[c,b,a,d])
    }
    func testCopyFeedbackIgnoresSelectionChangesAndExpiresAcrossDelayedUpdates() {
        var intent=CopyFeedbackIntent();let now=Date()
        XCTAssertFalse(intent.consume(now:now),"Selection changes alone must not say Copied")
        intent.request(now:now)
        XCTAssertTrue(intent.consume(now:now.addingTimeInterval(0.1)))
        XCTAssertFalse(intent.consume(now:now.addingTimeInterval(0.2)),"One copy must not label subsequent primary selections")
        intent.request(now:now)
        XCTAssertFalse(intent.consume(now:now.addingTimeInterval(3)),"Delayed unrelated clipboard data must not confirm a copy")
    }
    func testSessionListAndForwardCompatibleFields() throws {
        let list=try RemoteSession.parse("banner\n2\t6\t:11\t12345\t0\t@NONE\t0\textra\t:12\t67890\t0\t/tmp/owned.sock\t0\textra\n")
        XCTAssertEqual(list.map(\.display),[":11",":12"])
        XCTAssertNil(list[0].socket); XCTAssertEqual(list[1].socket,"/tmp/owned.sock")
        XCTAssertEqual(try RemoteSession.parse("0 5"),[])
    }
    func testSSHTerminalInheritsAgentSocketAndKeepsTerminalType() {
        let environment = Shell.sshTerminalEnvironment(inheriting: [
            "SSH_AUTH_SOCK": "/tmp/agent fixture=1",
            "PATH": "/custom/bin:/usr/bin",
            "TERM": "dumb",
        ])
        XCTAssertTrue(environment.contains("SSH_AUTH_SOCK=/tmp/agent fixture=1"))
        XCTAssertTrue(environment.contains("PATH=/custom/bin:/usr/bin"))
        XCTAssertTrue(environment.contains("TERM=xterm-256color"))
        XCTAssertTrue(environment.contains("LANG=en_US.UTF-8"))
        XCTAssertFalse(environment.contains("TERM=dumb"))
    }

    func testSSHReconnectDistinguishesTransportFailuresFromRejectedKeys() {
        XCTAssertTrue(Shell.isTransientSSHFailure("ssh: connect to host example.invalid port 22: Network is unreachable"))
        XCTAssertTrue(Shell.isTransientSSHFailure("kex_exchange_identification: read: Connection reset by peer"))
        XCTAssertTrue(Shell.isTransientSSHFailure("SSH command exceeded 20 seconds"))
        XCTAssertFalse(Shell.isTransientSSHFailure("Permission denied (publickey).\nConnection closed by peer"))
        XCTAssertFalse(Shell.isTransientSSHFailure("Host key verification failed."))
        XCTAssertFalse(Shell.isTransientSSHFailure("WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!"))
    }
    func testMalformedSessionListDoesNotSelectAnotherDesktop() {
        for input in ["1 5 :1 12", "1 5 :bad 12 0 @NONE 0", "1 5 :1 -1 0 @NONE 0", "1000000000 5"] {
            XCTAssertThrowsError(try RemoteSession.parse(input))
        }
    }
    func testShellQuotingPreservesQuotesAndSubstitution() {
        XCTAssertEqual(Shell.quote("a'$(touch /bad)"),"'a'\\''$(touch /bad)'")
        var p=Profile(host:"localhost",sshUser:"-bad",sshHost:"localhost")
        XCTAssertThrowsError(try p.validate()); p.sshUser="good"; XCTAssertNoThrow(try p.validate())
    }
    func testProfileBackwardCompatibilityForNewPresentationSettings() throws {
        var profile=Profile(host:"localhost")
        profile.tintHex="7AC8FF";profile.surfaceMode="terminal"
        let encoder=JSONEncoder(),decoder=JSONDecoder()
        let encoded=try encoder.encode(profile)
        XCTAssertEqual(try decoder.decode(Profile.self,from:encoded).tintHex,"7AC8FF")
        var legacy=try JSONSerialization.jsonObject(with:encoded) as! [String:Any]
        for key in ["tintHex","autoTintHex","surfaceMode","serverDirectory"] {legacy.removeValue(forKey:key)}
        let restored=try decoder.decode(Profile.self,from:JSONSerialization.data(withJSONObject:legacy))
        XCTAssertNil(restored.tintHex);XCTAssertNil(restored.surfaceMode)
    }
    func testReconnectInvariantsExhaustively() {
        for desired in [false,true] { for current in [false,true] { for flight in [false,true] { for action in [false,true] {
            let allowed=RetryPolicy.mayRetry(desired:desired,current:current,inFlight:flight,needsAction:action)
            if allowed { XCTAssertTrue(desired && current && !flight && !action) }
        } } } }
        XCTAssertEqual(RetryPolicy.delay(attempt:100,jitter:1),30)
    }
    func testHumanPrecedenceAndGenerationGuards() throws {
        var lease=InputLease(); let now=Date()
        try lease.acquire("agent",now:now)
        XCTAssertNoThrow(try lease.validate("agent",generation:1,expectedGeneration:1,geometry:2,expectedGeometry:2,connected:true,now:now))
        XCTAssertThrowsError(try lease.validate("agent",generation:2,expectedGeneration:1,geometry:2,expectedGeometry:2,connected:true,now:now))
        XCTAssertThrowsError(try lease.validate("agent",generation:1,expectedGeneration:1,geometry:3,expectedGeometry:2,connected:true,now:now))
        XCTAssertThrowsError(try lease.acquire("other",now:now))
        lease.human(now:now)
        XCTAssertThrowsError(try lease.acquire("agent",now:now.addingTimeInterval(1)))
        XCTAssertNoThrow(try lease.acquire("agent",now:now.addingTimeInterval(3)))
    }
    func testLetterboxingAndZoomCoordinateMapping() {
        let fit=ViewTransform(width:1000,height:1000,frameWidth:2000,frameHeight:1000)
        XCTAssertNil(fit.remote(x:10,y:100))
        XCTAssertEqual(fit.remote(x:500,y:500)?.0,1000)
        XCTAssertEqual(fit.remote(x:500,y:500)?.1,500)
        let zoom=ViewTransform(width:1000,height:1000,frameWidth:2000,frameHeight:1000,zoom:2,panX:100)
        XCTAssertEqual(zoom.remote(x:600,y:500)?.0,1000)
    }
    func testToolSchemasRequireGenerationForInput() {
        for name in ["screen_input","terminal_input"] {
            let tool=ToolDefinitions.all.first{$0.name==name}!
            XCTAssertTrue((tool.schema["required"] as! [String]).contains("generation"))
        }
        XCTAssertEqual(Set(ToolDefinitions.all.map(\.name)).count,ToolDefinitions.all.count)
    }
    func testCapturedDragCanReleaseAtFramebufferEdge() {
        let transform=ViewTransform(width:800,height:600,frameWidth:1600,frameHeight:900)
        XCTAssertNil(transform.remote(x:-50,y:50))
        XCTAssertEqual(transform.remote(x:-50,y:50,clamp:true)?.0,0)
        XCTAssertEqual(transform.remote(x:820,y:580,clamp:true)?.1,899)
        XCTAssertNil(ViewTransform(width:0,height:0,frameWidth:1600,frameHeight:900).remote(x:4,y:5,clamp:true))
    }
    func testPixelZoomUsesDrawableInsteadOfLogicalSize() {
        let transform=ViewTransform(width:800,height:600,frameWidth:1280,frameHeight:800,zoom:3)
        XCTAssertEqual(transform.pixelZoom(backingScale:2),0.8)
        XCTAssertEqual(transform.pixelZoom(backingScale:1),1.6)
        XCTAssertNil(ViewTransform(width:0,height:0,frameWidth:1280,frameHeight:800).pixelZoom(backingScale:2))
    }
    func testSplitFitsAfterWindowShrinksOrFilmstripOpens() {
        for available in [0.0,180,430,580,1000] {
            let room=max(0,available-SplitLayout.tabBarHeight-SplitLayout.dividerHeight)
            for preferred in [80.0,260,700] {
                let terminal=SplitLayout.terminalHeight(preferred:preferred,available:available)
                XCTAssertGreaterThanOrEqual(terminal,min(120,room/2));XCTAssertGreaterThanOrEqual(room-terminal,min(120,room/2))
            }
        }
    }
    func testCompactGridContainsEveryConnectionWithFixedColumns() {
        for count in 1...50 {
            let auto=GridLayout(count:count,width:1200,height:750)
            XCTAssertGreaterThanOrEqual(auto.capacity,count)
        }
        let fixed=GridLayout(count:17,width:1200,height:750,fixed:4)
        XCTAssertEqual(fixed.columns,4); XCTAssertEqual(fixed.rows,5); XCTAssertGreaterThanOrEqual(fixed.capacity,17)
        let six=GridLayout(count:6,width:1200,height:750)
        XCTAssertEqual(six.columns,3); XCTAssertEqual(six.rows,2)
    }
}
