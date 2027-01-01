import AppKit

func verifyRailMotion(_ check:(Bool,String)->Void) {
  let old=RailLayout(4,20),full=RailLayout(4,21)
  let add=RailMotion(kind:.gather,start:0,from:RailFrame(old),to:RailFrame(full))
  let touch=EdgeLight.contact
  check(add.frame(at:touch-0.01).count==20 && add.frame(at:touch).count==21,"count at contact")
  for left in [true,false] {
    let rim=full.rim(onLeft:left)
    check(abs(rim.x-full.center.x-(left ? -1:1)*RailLayout.radius)<0.001 && rim.y==full.center.y,"rim target")
  }
  check(add.frame(at:touch+0.145).scale>1.1 && add.frame(at:add.duration).scale==1,"intake pulse")
  check(RailFrame(RailLayout(0,0,unknown:2)).text=="?","unknown is not running")
  check(RailFrame(RailLayout(4,21,unknown:3)).text=="21","only confirmed sessions")
  let capsule=RunningRim(),header=RunningRim(radius:8,lineWidth:1.8)
  let center=CGPoint(x:60,y:521)
  for dark in [false,true] {
    let ink=Ink(dark:dark)
    capsule.update(RailFrame(full),ink:ink,reduced:false,scale:2)
    header.update(at:center,unknownOnly:false,ink:ink,reduced:false,scale:2)
    let a=capsule.layer.animation(forKey:"turn"),b=header.layer.animation(forKey:"turn")
    check(a != nil && a?.beginTime==b?.beginTime && a?.duration==b?.duration,"running icons rotate in sync")
    check(header.layer.position==center && header.layer.colors as? [CGColor] == capsule.layer.colors as? [CGColor],
          "running icons share gradient")
    header.update(at:center,unknownOnly:false,ink:ink,reduced:true,scale:2)
    check(header.layer.animation(forKey:"turn")==nil,"reduced motion stops header ring")
    header.update(at:center,unknownOnly:true,ink:ink,reduced:false,scale:2)
    check(header.layer.animation(forKey:"turn")==nil,"unknown-only header stays still")
  }
  for count in [1,21,30,31,100,198] {
    let row=RailLayout(4,count)
    check(row.height==full.height && row.center==full.center && RailFrame(row).text==String(count),"fixed ring row")
  }
  let empty=RailFrame(RailLayout(0,0))
  let first=RailMotion(kind:.gather,start:0,from:empty,to:RailFrame(RailLayout(0,1)))
  check(first.frame(at:0).opacity==0 && first.frame(at:touch).text=="1","first ring")

  for unread in [0,1,4,10,11,12,18] {
    for running in [1,21,100] {
      let before=RailLayout(unread,running),after=RailLayout(unread+1,running-1)
      for rank in Set([0,unread/2,unread]) {
        let slot=after.slot(rank)
        let m=RailMotion(kind:.transfer(slot),start:0,from:RailFrame(before),to:RailFrame(after))
        let release=RailMotion.release
        check(m.frame(at:release-0.01).count==running,"count before release")
        let start=m.frame(at:release)
        check(start.count==running-1 && start.scale<0.9,"release once")
        if unread<12 {
          var others=start.ys;others.remove(at:slot)
          check(others==m.from.ys,"make room at actual insertion rank")
        }
        for left in [true,false] {
          let point=start.releasePoint(onLeft:left)
          check(abs(point.x-start.center.x-(left ? -1:1)*RailLayout.radius*start.scale)<0.001,"split on rim")
        }
        var previous=before.height
        for i in 0...120 {
          let f=m.frame(at:Double(i)/100)
          check(abs(f.height-previous)<2,"smooth clock movement")
          previous=f.height
        }
        let end=m.frame(at:m.duration)
        check(end.ys==m.to.ys && end.height==after.height && end.opacity==(running>1 ? 1:0),"clean handoff")
      }
    }
  }
  let release=10.0+RailMotion.release
  let origin=RailFrame(full).releasePoint(onLeft:false),edge=CGPoint(x:60,y:origin.y+16)
  let mint=rgb(0x65DFAB),blue=rgb(0x75B5FF)
  let dot=EdgeLight.splitDot(from:origin,to:edge,mint:mint,blue:blue,release:release)
  func track(_ key:String)->CAKeyframeAnimation {
    guard let a=dot.animation(forKey:key) as? CAKeyframeAnimation else {
      preconditionFailure("missing split animation: "+key)
    }
    return a
  }
  let x=track("position.x"),y=track("position.y"),tint=track("backgroundColor")
  let wave=release+EdgeLight.transfer
  check((x.values as? [CGFloat])==[origin.x,edge.x] && (y.values as? [CGFloat])==[origin.y,edge.y],"one point travels to screen edge")
  check(x.beginTime==release && abs(x.beginTime+x.duration-wave)<0.001 && abs(y.beginTime+y.duration-wave)<0.001,"wave starts at dot contact")
  check(tint.beginTime>release && tint.beginTime+tint.duration<=wave,"green becomes blue before expansion")
  check((tint.values as? [CGColor])==[mint.cgColor,blue.cgColor],"tint matches both ends")
  let stretch=track("transform.scale.y")
  check(stretch.beginTime<wave && stretch.beginTime+stretch.duration>wave,"dot opens into vertical light")
  check(track("opacity").beginTime+track("opacity").duration>wave,"dot overlaps blue wave")
  check(RailMotion.shift<EdgeLight.transfer+EdgeLight.barContact,"layout settles before bar lands")
  for side:CGFloat in [-1,1] {
    let edge:CGFloat=side>0 ? 0:132
    for width:CGFloat in [19,28] {
      for i in 0...20 {
        let start=EdgeLight.startingScale
        let scale=start+(1-start)*CGFloat(i)/20
        let center=EdgeLight.barCenter(edge:edge,side:side,width:width,scale:scale)
        let gap=(center-edge)*side-width*scale/2
        check(gap <= 0 && gap >= -1.001,"forming bar touches display edge")
      }
    }
  }
  check(EdgeLight.meet>EdgeLight.gather && EdgeLight.barSlide-EdgeLight.meet>=0.1,
        "edge light converges before the bar forms")
  check(EdgeLight.barContact-EdgeLight.barSlide>=0.35,"fully formed bar has time to slide")
  let interim=add.frame(at:touch+0.11)
  let interrupt=RailMotion(kind:.transfer(2),start:0,from:interim,to:RailFrame(RailLayout(5,20)))
  check(interrupt.frame(at:0).scale==interim.scale && interrupt.frame(at:0).count==21,"resume visible frame")
  check(interrupt.frame(at:2).count==20,"latest state wins")
}
