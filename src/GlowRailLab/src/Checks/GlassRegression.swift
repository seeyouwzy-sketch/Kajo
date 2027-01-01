import AppKit
import WebKit
extension Lab {
  func probe(){
    let v=studio
    show(.current,pin:true)
    v.selectGroup(true)
    let host=backdrop!.contentView!
    let page=NSView(frame:host.bounds);page.wantsLayer=true
    page.layer!.backgroundColor=rgb(0xF5F6F8).cgColor
    if let path=ProcessInfo.processInfo.environment["GLASS_TEST_BACKGROUND"],
       let image=NSImage(contentsOfFile:path){
      let img=NSImageView(frame:boxAt(-33,-92,450,471))
      img.image=image;img.imageScaling = .scaleAxesIndependently
      page.addSubview(img)
    }
    host.addSubview(page)
    let block=NSView(frame:boxAt(0,137,560,95))
    block.wantsLayer=true
    func clarity(_ value:Int){
      self.web.evaluateJavaScript("claritySlider.value=\(value);applyClarity()")
    }
    clarity(100)
    func sample(_ name:String){
      self.check(v.shown && v.green && !v.isRecent && v.ink.dark && v.index==0,"unchanged running list")
      let d=v.ink.clarity
      self.check(d.value==100 && d.opacity(0.21)==0,"maximum clarity preserved")
      self.check(v.stack.subviews.filter{!$0.isHidden}.count==v.stack.visibleCount,"one pane per visible card")
      self.mark(name)
    }
    page.addSubview(block)
    block.layer!.backgroundColor=rgb(0x39486C).cgColor
    let light=NSView(frame:boxAt(0,0,560,137))
    light.wantsLayer=true;light.layer!.backgroundColor=rgb(0x246A21).cgColor;page.addSubview(light)

    after(1.12){self.mark("c0")}

    after(1.64){sample("c1")}
    after(2.29){sample("c2")}
    after(2.80){v.aim(4.2,immediate:true)}
    after(3.42){v.aim(0,immediate:true)}
    after(3.61){sample("c3")}
    after(4.20){sample("c4")}
    after(4.63){self.show(.recent,pin:true)}
    after(5.35){self.show(.current,pin:true)}
    after(5.50){sample("c5")}
    after(6.21){sample("c6")}
    after(6.77){v.slow=false;v.aim(3)}
    after(7.65){v.aim(0)}
    after(7.97){sample("c7")}
    after(8.58){sample("c8")}
    after(9.20){sample("c9")}
    after(9.7){self.web.evaluateJavaScript("$('theme').click()")}
    after(10.18){v.aim(4.2,immediate:true)}
    after(10.82){v.aim(0,immediate:true)}
    after(11.45){
      self.check(!v.ink.dark && v.ink.clarity.value==100,"light and clear")
      self.mark("daylight")
    }
    after(12.0){self.web.evaluateJavaScript("$('theme').click()")}
    after(12.55){sample("returned")}
    after(13.05){
      // Once both sizes have appeared, repeating the same sequence must
      // not allocate more material views or change their stacking order.
      let ids=v.stack.subviews.map(ObjectIdentifier.init)
      for _ in 0..<12 {v.aim(4.2,immediate:true);v.aim(0,immediate:true)}
      self.check(ids==v.stack.subviews.map(ObjectIdentifier.init),"bounded reuse")
    }
    after(13.72){sample("repeat")}
    after(14.3){exit(0)}
  }
}
