import AppKit
import WebKit

let root=URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
let bundled=Bundle.main.bundleURL.pathExtension=="app"
let resources=bundled ? (Bundle.main.resourceURL ?? root):root
// Saved mock combinations must survive replacing the installed bundle.
let combinations:URL = {
  let directory=bundled ? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Kajo",isDirectory:true):root
  return directory.appendingPathComponent("combinations.json")
}()
let verify=CommandLine.arguments.contains("--verify")
let exercise=CommandLine.arguments.contains("--exercise")
let record=CommandLine.arguments.contains("--record")
let quarter=CommandLine.arguments.contains("--quarters")
let spacing=CommandLine.arguments.contains("--spacing")
let positionCheck=CommandLine.arguments.contains("--position")
let pairCheck=CommandLine.arguments.contains("--pair")
let checking=pairCheck || positionCheck || spacing || CommandLine.arguments.contains("--compare") || CommandLine.arguments.contains("--heights") || CommandLine.arguments.contains("--samples") || CommandLine.arguments.contains("--beams") || verify || exercise || record || quarter

final class Lab:NSObject,NSWindowDelegate,WKScriptMessageHandler {
  let quota = QuotaBadge(registry: liveMode
    ? QuotaRegistry.live
    : QuotaRegistry(adapters: AgentProvider.allCases.map(SimulatedQuotaAdapter.init)))
  let isLive = liveMode
  weak var monitor:LiveMonitor?
  weak var displays:DisplayController?
  var position=RailPosition()
  var drag:RailDrag?
  var snap:RailSnap?
  var snapClock:CADisplayLink?
  var screen:NSScreen!
  var panel:NSPanel!,control:NSWindow!,web:WKWebView!
  var backdrop:NSPanel?
  let studio=Studio(frame:.zero)
  let archive=Studio(frame:.zero)
  let attention=Studio(frame:.zero)
  private(set) var fan:AttentionAccessory?
  let marked=Studio(frame:.zero)
  var deck:Studio {
    switch active {
    case .urgent:return attention
    case .recent:return archive
    case .marked:return marked
    default:return studio
    }
  }
  var sessions:SessionPreferences {displays?.sessions ?? SessionPreferences()}
  var flightID:String?
  var demo:Bool {!checking || pairCheck}
  var testing:Bool {demo && active != nil}
  let surface=Surface(frame:.zero)
  let edge=EdgeLight()
  var landing:LandingRing?
  let entry=Entry(frame:.zero)
  let host=GlassHost(frame:.zero)
  var rail:NSPanel!
  let flows=Lane.allCases.filter{liveMode || $0 != .marked}.map{key -> TextFlowView in
    let view=TextFlowView(frame:.zero);view.lane=key;return view
  }
  var outsideClicks:OutsideClicks?
  var active:Lane?
  var last:Lane = .current
  var flow:TextFlowView {flows[(active ?? last).rawValue]}
  var data:Feed!
  var folders=SessionFolders()
  var folderPage:FolderPage?
  var history:[Row]=["检查上周迭代记录","整理交互评审纪要","修复菜单栏定位","校对多语言文案","跟进内测反馈","整理设计规范","确认导出路径"].enumerated().map{ i,t in
    Row(id:"history-\(i)",title:t,dir:i%2==0 ? "Apps/听潮":"",s:8,a:[1,3,0,2,4,6,5][i],wait:[2,7,13,19,25,38,49][i])
  }
  let panelExit=HoverExit()
  var hoverWork:DispatchWorkItem?
  var over:Lane?
  var pinned=false
  var started=false
  func windowWillClose(_ notification:Notification){NSApp.terminate(nil)}
  func placeRail(){
    let a=(drag?.destination ?? screen!).visibleFrame,h=entry.windowHeight
    var box=position.rail(in:a,height:h,dragging:drag?.center)
    if let snap {
      box.origin.x=snap.x(at:CACurrentMediaTime()).rounded()
    } else if let center=drag?.center,!entry.reduced {
      box.origin.x=RailSnap.dragX(center.x-box.width/2,in:a).rounded()
    } else if let caughtX=drag?.caughtX,drag?.center==nil {
      box.origin.x=caughtX
    } else if checking {
      let top=clamp(floor(a.midY+116)+entry.viewOffset,a.minY+h,a.maxY)
      box.origin.y=top-h
    }
    // Reserve one window for the entire split. Interpolate between the
    // clamped end positions so the stem never jumps near a screen edge.
    entry.bookmarkInset=entry.bookmarkSpace
    if entry.bookmarkMotion != nil {
      let closed=position.rail(in:a,height:h-entry.bookmarkSpace)
      entry.bookmarkInset-=(closed.minY-box.minY)*(1-entry.bookmarkPose.travel/BookmarkPose.distance)
    }
    // Grow downwards without moving the capsule except at the screen edge.
    let extra = quota.extraHeight
    if extra > 0 {
      box.origin.y=max(a.minY+RailPosition.margin,box.minY-extra)
      box.size.height+=extra
      quota.setFrameOrigin(CGPoint(x:(box.width-quota.frame.width)/2,y:h-2))
    }
    if rail.frame != box {rail.setFrame(box,display:false)}
    quota.sync()
    entry.beacon.position(rail:rail,screen:a,cap:railMoving || fan != nil ? 0:entry.cap,topInset:entry.bookmarkInset)
    fan?.sync()
  }
  func layoutPanel() {
    guard let panel,let screen,let rail else{return}
    let a=screen.visibleFrame
    placeRail()
    guard let active else{return}
    let size=CGSize(width:Rack.width,height:testing ? 560:flow.paneHeight)
    var frame=position.panel(in:a,beside:rail.frame,size:size)
    if active == .urgent,let fan {frame=fan.panelFrame(size)}
    if checking && active == .urgent && !testing {
      frame.origin.x+=14
      let y=floor(a.midY+116)-Entry.signalY+AttentionLayout.firstCenter*frame.height/size.height-frame.height
      frame.origin.y=floor(clamp(y,a.minY+6,a.maxY-frame.height-6))
    }
    panel.setFrame(frame,display:false)
    host.bounds=CGRect(origin:.zero,size:size)
    surface.frame=host.bounds;flow.frame=host.bounds
    surface.isHidden=testing
    if testing {
      surface.clear()
      deck.frame=host.bounds
      folderPage?.frame=host.bounds
      return
    }
    surface.configure(active,flow.rows.count,dark:data.dark)
    flow.needsDisplay=true
  }
  func start(on screen:NSScreen) {
    self.screen=screen
    archive.lane = .recent;attention.lane = .urgent;marked.lane = .marked
    let decks = isLive ? [studio,archive,attention,marked]:[studio,archive,attention]
    for deck in decks {
      deck.lab=self
      deck.addSubview(deck.stack);deck.addSubview(deck.bands)
    }
    if demo {entry.studio=studio}
    let a=screen.visibleFrame
    if checking {
      let area=pairCheck ? CGRect(x:a.maxX-560,y:a.midY-304,width:560,height:608):a
      let b=NSPanel(contentRect:area,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
      let wallpaper=NSImageView(frame:CGRect(origin:CGPoint(x:a.minX-area.minX,y:a.minY-area.minY),size:a.size))
      wallpaper.image=NSImage(contentsOfFile:"/System/Library/Desktop Pictures/Sonoma.heic")
      wallpaper.imageScaling = .scaleAxesIndependently
      let base=NSView(frame:CGRect(origin:.zero,size:area.size))
      base.addSubview(wallpaper);b.contentView=base;b.hidesOnDeactivate=false;b.ignoresMouseEvents=true
      b.level=NSWindow.Level(rawValue:6);b.orderFrontRegardless();backdrop=b
    }
    panel=SessionPanel(contentRect:CGRect(x:0,y:0,width:Rack.width,height:Rack.height),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    panel.isOpaque=false;panel.backgroundColor = .clear;panel.hasShadow=false
    panel.isFloatingPanel=true;panel.hidesOnDeactivate=false
    panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
    panel.ignoresMouseEvents=checking || displayCheck
    panel.level=NSWindow.Level(rawValue:checking ? 26:4)
    host.frame=panel.contentView!.bounds;host.wantsLayer=true
    panel.contentView=host
    surface.wantsLayer=true;host.addSubview(surface)
    panel.acceptsMouseMovedEvents=true
    rail=NSPanel(contentRect:CGRect(origin:.zero,size:Entry.size),styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
    rail.isOpaque=false;rail.backgroundColor=NSColor.black.withAlphaComponent(0.008)
    rail.hasShadow=false;rail.hidesOnDeactivate=false;rail.ignoresMouseEvents=checking || displayCheck
    rail.acceptsMouseMovedEvents=true
    rail.level=NSWindow.Level(rawValue:checking ? 27:5)
    rail.collectionBehavior=panel.collectionBehavior
    if demo {fan=AttentionAccessory(self)}
    let holder=GlassHost(frame:CGRect(origin:.zero,size:Entry.size))
    rail.contentView=holder;entry.attach(holder)
    // Native UI checks inject sample rows without a live monitor. They must
    // never trigger real provider reads as a side effect of showing a card.
    if !checking && !displayCheck && ((isLive && monitor != nil) || CommandLine.arguments.contains("--simulate")) {
      holder.addSubview(quota)
      quota.owner=self
    }
    entry.onResize={[weak self] in self?.placeRail()}
    entry.onReduce={[weak self] in self?.cancelFlight();self?.finishSnap();self?.fan?.finish()}
    for deck in decks {
    deck.wantsLayer=true
    deck.onMove={[weak self,weak deck] p in
      guard let self,!checking,self.drag==nil,self.snap==nil else{return}
      deck?.track(p)
      self.hover(nil)
    }
    }
    entry.onMove={[weak self] point in
      guard !checking else{return}
      guard let self,self.drag==nil,self.snap==nil,self.folderPage==nil else{return}
      let lane=point.flatMap { self.entry.covers($0) ? self.entry.hit($0):nil }
      if self.demo {self.studio.railMove(lane == .current ? point:nil)}
      self.hover(lane)
    }
    entry.owner=self
    for v in flows {
      v.wantsLayer=true
      v.onMove={[weak self,weak v] p in
        v?.track(p)
        guard let self,!checking else{return}
        self.hover(nil)
      }
      v.onCollapse={[weak self] in self?.show(nil)}
      v.onResolve={[weak self] row in self?.resolveMock(row)}
      v.onView={[weak self] row in self?.visit(row)}
      if v.lane == .current {
        v.onCenter={[weak self] a,b,t in
          guard let self else{return}
          if self.demo {return}
          self.entry.follow(a,b,t)
        }
      }
      v.onPosition={[weak self,weak v] x,n,play in
        guard let self,!self.isLive,self.active==v?.lane,!self.testing else{return}
        self.web.evaluateJavaScript("position(\(x),\(n),\(play))")
      }
      v.onLabel={[weak self] text in self?.web?.callAsyncJavaScript("document.getElementById('tip').textContent=line",arguments:["line":text],in:nil,in:.page,completionHandler:nil)}
    }
    if isLive {
      history.removeAll()
      return
    }
    let config=WKWebViewConfiguration();config.websiteDataStore = .nonPersistent()
    config.userContentController.add(self,name:"feed")
    web=WKWebView(frame:.zero,configuration:config)
    control=NSWindow(contentRect:NSRect(x:a.minX+18,y:a.minY+16,width:max(375,min(670,a.width-535)),height:a.height-64),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
    control.title="Kajo   /   分区叠卡 · 模拟数据"
    control.isReleasedWhenClosed=false;control.delegate=self;control.contentView=web
    control.minSize=NSSize(width:380,height:480)
    if checking {control.level=NSWindow.Level(rawValue:7)}
    var html=try! String(contentsOf:resources.appendingPathComponent("panel.html"),encoding:.utf8)

    if checking {
      html=html.replacingOccurrences(of:"preset(24)",with:pairCheck ? "preset(24)":positionCheck ? "preset(23)":spacing ? "preset(22)":exercise ? "preset(14)":"preset(21)")
    }
    if !checking && CommandLine.arguments.contains("--preview-attention") {
      html=html.replacingOccurrences(of:"\npreset(24)\n",with:"\ndarkMode=false;preset(25)\n")
    }
    if !checking,let data=try? Data(contentsOf:combinations),
       let _=try? JSONSerialization.jsonObject(with:data) as? [Any] {
      html=html.replacingOccurrences(of:"/*restore*/",with:"saved=JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('"+data.base64EncodedString()+"'),c=>c.charCodeAt(0))));")
    }
    web.loadHTMLString(html,baseURL:nil);control.orderFrontRegardless()
    if checking {after(40){print("timeout");fflush(stdout);exit(2)}}
  }
  func userContentController(_ u:WKUserContentController,didReceive m:WKScriptMessage) {
    guard !isLive else{return}
    guard m.frameInfo.isMainFrame else{return}
    if let message=m.body as? [String:Any] {
      if let key=message["op"] as? String {
        let value=CGFloat((message["x"] as? NSNumber)?.doubleValue ?? 0)
        if key=="clarity" {
          guard value.isFinite else{return}
          let setting=GlassClarity(value)
          entry.ink.clarity=setting;entry.needsDisplay=true
          surface.ink.clarity=setting;surface.refreshHeading();surface.needsDisplay=true
          if testing {deck.composeDeck()}
          return
        }
        if key=="group",demo {
          studio.selectGroup(value==1);show(.current,pin:true);return
        }
        if key=="speed" {[studio,archive,attention].forEach{$0.command(key,value)}}
        if testing && !["intensity","lane","toggle","close","next","speed"].contains(key){
          deck.command(key,value);return
        }
        switch key {
        case "intensity":
          guard [0,1,2].contains(value) else{return}
          entry.beacon.strength=Int(value)
          entry.refresh();placeRail()
        case "lane":if let lane=Lane(rawValue:Int(value)),lane != .marked {show(lane,pin:true)}
        case "toggle":show(active==nil ? (entry.hasNew ? .urgent:last):nil,pin:true)
        case "close":show(nil)
        case "next":
          if active != .urgent {show(.urgent,pin:true);if demo {return}}
          if testing {deck.command("next")} else {flow.perform("next")}
        case "speed":flows.forEach{$0.perform(key,value)}
        default:flow.perform(key,value)
        }
        return
      }
      if let saved=message["save"] as? [[Any]],!checking {
        do {
          try FileManager.default.createDirectory(at:combinations.deletingLastPathComponent(),withIntermediateDirectories:true)
          try JSONSerialization.data(withJSONObject:saved).write(to:combinations,options:.atomic)
        }
        catch {web.evaluateJavaScript("$('msg').textContent='保存失败，本次仍可使用'")}
      }
      return
    }
    guard let raw=m.body as? String,let feed=try? JSONDecoder().decode(Feed.self,from:Data(raw.utf8)) else{return}
    apply(feed)
  }
  func after(_ t:Double,_ f:@escaping ()->Void){
    guard checking else {DispatchQueue.main.asyncAfter(deadline:.now()+t,execute:f);return}
    // Keep screen capture checkpoints independent of background timer coalescing.
    let timer=DispatchSource.makeTimerSource(flags:.strict,queue:.main)
    timer.schedule(deadline:.now()+t,leeway:.milliseconds(4))
    timer.setEventHandler{timer.cancel();f()}
    timer.resume()
  }
  func check(_ ok:Bool,_ name:String) {
    if !ok {print("FAIL",name);fflush(stdout);exit(3)}
  }
 }
#if KAJO_PRIORITY_CHECKS
if CommandLine.arguments.contains("--priority-check") { runPriorityAcceptance() }
#endif
if CommandLine.arguments.contains("--offline") {
  func requireCheck(_ passed:Bool,_ message:String) {
    if !passed { print("FAIL", message); exit(3) }
  }
  verifyQuota(requireCheck)
  verifyVendorQuotas(requireCheck)
  verifySQLitePolicy(requireCheck)
  verifyAgentLogFormats(requireCheck)
  verifyProviderHooks(requireCheck)
  verifyLivePolling(requireCheck)
  verifyACPIndex(requireCheck)
  verifyKajoPluginExport(requireCheck)
  verifyCodexServer(requireCheck)
  verifyCodexCatalog(requireCheck)
  verifyCodexRollout(requireCheck)
  verifyCardAnswers(requireCheck)
  verifyAgentData(requireCheck)
  print("PASS Codex catalog, rollout, paginated history, receipt changes and restart")
  verifyAntigravityAdapter(requireCheck)
  verifyGrokAdapter(requireCheck)
  verifyGrokWindow(requireCheck)
  verifyZCodeAdapter(requireCheck)
  verifyMiniMaxAdapter(requireCheck)
  verifyTraeAdapter(requireCheck)
  verifyKimiAdapter(requireCheck)
  verifyAgentStream(requireCheck)
  print("PASS ordered reply streams, snapshot fallback, isolation and cancellation")
  verifyWorkBuddyAdapter(requireCheck)
  verifyConfigPatchManager(requireCheck)
  verifyBatchConnection(requireCheck)
  print("PASS all \(AgentProvider.allCases.count) providers and config ledger offline checks")
  verifyDeckBounds(requireCheck)
  verifyAttentionFan(requireCheck)
  verifyScrollRefresh(requireCheck)
  verifyPreviewDrawing(requireCheck)
  verifySessionTitles(requireCheck)
  print("PASS deck bounds")
  verifyRailMotion(requireCheck)
  print("PASS running ring and blue transfer")
  verifyDisplayPlacement(requireCheck)
  print("PASS display selection, placement and persistence")
  verifySessionPreferences(requireCheck)
  verifyHistorySearch(requireCheck)
  verifySessionFolders(requireCheck)
  exit(0)
}
if CommandLine.arguments.contains("--kajo-minimax-mcp") {
  KajoMiniMaxBridge.run()
  exit(0)
}
if let hookIndex = CommandLine.arguments.firstIndex(of: "--record-hook"),
   CommandLine.arguments.indices.contains(hookIndex + 1) {
  let name=CommandLine.arguments[hookIndex+1]
  guard ProviderHook.provider(name) != nil else {exit(1)}
  let data=FileHandle.standardInput.readData(ofLength:(1<<20)+1)
  if name == "codex" {
    if CodexHook.receive(data) {
      if !ProviderHook.receive(name,data:data) { ProviderHook.stamp(name) }
    }
  } else if TraeEdition(rawValue:name) != nil {
    if ProviderHook.receive(name,data:data) || ProviderHook.decode(name,data:data,now:Date()) != nil {
      _ = KajoHookRecorder.runCLI(edition:name,stdin:data)
    }
  } else {
    ProviderHook.receive(name,data:data)
  }
  // Observer hooks never block or inject a prompt. Some hosts interpret
  // even a plain JSON object on stdout as additional model context.
  if name=="codex" || name=="agy" {print("{}")}
  if name == "grok-window" {
    // The prompt observer must never veto a submission or add model context.
    let event = (try? JSONSerialization.jsonObject(with:data) as? [String:Any])?["hook_event_name"] as? String
    print(event == "beforeSubmitPrompt" ? #"{"continue":true}"# : "{}")
  }
  exit(0)
}
if CommandLine.arguments.contains("--check-codex-sources") {
  compareCodexSources()
  exit(0)
}
if CommandLine.arguments.contains("--check-live-history") {
  checkLiveHistory()
  exit(0)
}
if let arg = CommandLine.arguments.first(where: { $0 == "--check-live" || $0.hasPrefix("--check-live=") }) {
  let filter = arg.hasPrefix("--check-live=") ? String(arg.dropFirst("--check-live=".count)) : nil
  checkLive(providerFilter: filter)
  exit(0)
}
let app=NSApplication.shared
if CommandLine.arguments.contains("--check-live-scroll") {
  guard liveMode else {exit(2)}
  app.setActivationPolicy(.prohibited)
  checkLiveScroll()
  exit(0)
}
app.setActivationPolicy(.accessory)
let displays=DisplayController()
app.delegate=displays;app.run()
