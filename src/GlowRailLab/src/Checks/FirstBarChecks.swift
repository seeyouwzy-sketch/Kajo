import AppKit

extension Lab {
  func verifyFirstBar() {
    show(nil)
    func row(_ id:String,_ status:Int)->Row {
      Row(id:id,title:"模拟任务",dir:"",s:status,a:0,wait:0)
    }
    func update(_ rows:[Row],reset:Bool=false){
      self.apply(Feed(visible:rows,dark:false,closed:true,replace:reset,slow:false))
    }
    let done=row("a",4),other=row("b",6)
    func run(transfer:Bool,refresh:Bool) {
      update(transfer ? [row("a",6),other]:[other],reset:true)
      self.after(0.4){
        self.check(self.studio.rail.n==0,"no initial bars")
        update([done,other])
        self.check(self.studio.rail.n==1,"first bar")
        if self.entry.reduced {
          self.check(self.edge.barLayer==nil && self.entry.waitingForLight==nil,"reduced first bar")
          return
        }
        let edge=self.edge
        guard let bar=edge.barLayer else {self.check(false,"missing first flight");return}
        let delay=transfer ? RailMotion.release+EdgeLight.transfer:0
        if refresh {
          self.after(0.42){update([done,other,row("c",8)])}
          self.after(0.81){update([done,row("b",5),row("c",8)])}
        }
        for t in [0.30,0.80,1.20,1.47,1.79] {
          self.after(delay+t){
            guard edge.panel.isVisible,edge.barLayer===bar,let stroke=bar.presentation(),
                  let wave=edge.panel.contentView?.layer?.sublayers?.first?.presentation()
            else {self.check(false,"first flight interrupted");return}
            self.check((self.entry.waitingForLight != nil)==(t<EdgeLight.barContact),"first bar handoff")
            if t<EdgeLight.meet {
              self.check(wave.opacity>0.7 && stroke.opacity<0.1,"edge light before first bar")
            } else {
              let distance=abs(stroke.position.x-bar.position.x)
              self.check(stroke.opacity>0.7,"visible first stroke")
              if t<EdgeLight.barContact {
                self.check(distance>0.3,"first bar slides before landing")
              } else {self.check(distance<0.1,"first bar landed")}
            }
          }
        }
      }
    }
    after(0.4){run(transfer:true,refresh:false)}
    after(4){run(transfer:true,refresh:true)}
    after(7.6){run(transfer:false,refresh:true)}
    after(10.6){
      let tracker=LocalCompletionTracker()
      let start=Date()
      func sample(_ phase:AgentPhase,_ read:ReadState,_ t:Double)->Row {
        let now=start.addingTimeInterval(t)
        let session=AgentSession(provider:.workbuddy,id:"fixture",client:.desktop,title:"模拟任务",
          cwd:"",turnID:"turn",phase:phase,message:"",read:read,started:start,updated:now)
        return tracker.reconcile([session],now:now)[0].row(now:now)
      }
      update([sample(.running,.read,0),other],reset:true)
      self.after(0.35){update([sample(.completed,.read,0.35),other])}
      self.after(0.45){
        let first=sample(.completed,.unread,0.45)
        self.check(first.suppressArrival != true,"delayed native unread is a live arrival")
        update([first,other])
        self.check(sample(.completed,.unread,0.6).suppressArrival==true,"no duplicate arrival")
      }
      self.after(1.43){
        guard !self.entry.reduced else{return}
        let wave=self.edge.panel.contentView?.layer?.sublayers?.first?.presentation()
        self.check(self.edge.departure != nil && (wave?.opacity ?? 0)>0.7 &&
                   self.entry.waitingForLight != nil,"delayed receipt keeps green departure and edge light")
      }
      self.after(2.94){
        self.check(self.entry.waitingForLight==nil && self.studio.rail.n==1,"delayed receipt lands")
      }
    }
    after(14.2){
      update([other],reset:true)
      update([done,other])
      update([other])
      self.check(self.edge.barLayer==nil && self.entry.waitingForLight==nil,"removed target cancels flight")
      print("PASS first bar, unrelated refresh, direct arrival and cancellation")
      fflush(stdout);exit(0)
    }
  }
}
