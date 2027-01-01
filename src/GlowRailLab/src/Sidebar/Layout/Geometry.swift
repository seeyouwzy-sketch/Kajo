import AppKit
import QuartzCore

struct Row:Decodable,Equatable {
  let id,title,dir:String
  let s,a,wait:Int
  var minutes:Int?=nil,age:Int?=nil
  var live:LiveDetail?=nil
  var suppressArrival:Bool?=nil
  // Live-only. Simulated input and saved layouts do not carry session history.
  var replyStream:ReplyStream?=nil
  var quotaTurns:[QuotaTurn]=[]
  private enum CodingKeys:String,CodingKey {
    case id,title,dir,s,a,wait,minutes,age,live,suppressArrival,project,viewedState
  }
  static let agentNames=AgentProvider.allCases.map(\.rawValue)
  var project:ProjectBinding?=nil
  var agent:String {project?.agent ?? (Self.agentNames.indices.contains(a) ? Self.agentNames[a] : Self.agentNames[0])}
  var indexedOnly:Bool {project != nil && live == nil}
  var viewedState:Int?=nil
  var status:String {indexedOnly ? "仅项目索引":live != nil && s==8 ? (live?.phase == .unknown ? "状态未知":"最近会话"):["待审批","待接入","待回答","失败","完成未读","执行中 · 有进展","执行中","状态未知","最近查看"][s]}
  var waiting: String {
    if (live != nil || indexedOnly) && s==8 {return stamp(liveMode:true)}
    if s<3 {return waitLabel}
    return s==8 ? (wait==0 ? "刚刚查看":"\(wait) min 前查看") : s==7 ? "\(wait) min 前更新":""
  }
  var folder:String {
    if let project {return project.name}
    if live != nil {return ""}
    let folder=dir.hasSuffix("工作台") ? dir : (dir as NSString).lastPathComponent
    return folder
  }
  var origin:String { folder.isEmpty ? (liveSource ?? agent) : (liveSource ?? agent)+" · "+folder }
  var detail:String {[origin,waiting,status].filter{!$0.isEmpty}.joined(separator:" · ")}
  var urgent:Bool {s<4}
  var liveSource:String? {
    if let source=project?.source {return source}
    guard let live else{return nil}
    return live.provider.rawValue + (live.client == .desktop ? " Desktop":" CLI")
  }
  var liveMessage:String {
    guard let live else{return ""}
    return live.message.trimmingCharacters(in:.whitespacesAndNewlines)
  }
}
struct Feed:Decodable {
  let visible:[Row]
  let dark,closed,replace,slow:Bool
  var agent:Int?=nil
  // Only local projections carry the shared index. The simulator supplies rows.
  var preparedFolders:SessionFolders?=nil
  private enum CodingKeys:String,CodingKey {case visible,dark,closed,replace,slow,agent}
}
func clamp(_ value:CGFloat,_ low:CGFloat,_ high:CGFloat)->CGFloat {
  max(low,min(high,value))
}
struct Pose {
  let y,scale,alpha:CGFloat
}
// A fixed table describes the five surfaces. Moving text samples a smooth
// path through their centres. There are no synthetic sessions at the ends.
enum Rack {
  static let width:CGFloat=472, height:CGFloat=490, mid:CGFloat=250
  static let positions:[CGFloat]=[-237,-168,-91,0,91,168,237]
  static let size:[CGFloat]=[0.50,0.77,0.89,1,0.89,0.77,0.50]
  static let heights:[CGFloat]=[63,74,91,74,63]
  static let viewport=CGRect(x:0,y:34,width:width,height:430)
  static func card(_ k:Int) -> CGRect {
    let w = 438*size[k+1], h=heights[k]
    return CGRect(x:(width-w)/2,y:mid+positions[k+1]-h/2,width:w,height:h)
  }
  static func interpolate(_ values:[CGFloat],_ value:CGFloat)->CGFloat {
    let f=clamp(value+1,0,6),k=min(5,Int(f)),t=f-CGFloat(k)
    let a=values[max(0,k-1)],b=values[k],c=values[k+1],d=values[min(k+2,6)]
    return b+0.5*t*((c-a)+t*((2*a-5*b+4*c-d)+t*(3*(b-c)+d-a)))
  }
  static func shift(_ count:Int)->CGFloat {
    guard count>0,count<5 else{return 0}
    return card((5-count)/2).minY-50
  }
  static func panelHeight(_ count:Int)->CGFloat {
    guard count>0 else{return 133}
    if count>=5 {return height}
    return card((5-count)/2+count-1).maxY-shift(count)+25
  }
  static func pose(_ slot:CGFloat,reduce:Bool=false)->Pose {
    // One continuous coordinate for both lines; no per-slot easing or reflow.
    let t=reduce ? slot.rounded():slot
    let edge=clamp((min(t,4-t)+0.32)/0.28,0,1)
    return Pose(y:mid+interpolate(positions,t),scale:interpolate(size,t),
                alpha:edge*edge*(3-2*edge))
  }
  static func range(_ first:CGFloat,_ count:Int)->Range<Int> {
    let start=max(0,Int(floor(first)))
    return min(start,count)..<min(count,start+6)
  }
  static func slot(_ i:Int,first:CGFloat,count:Int)->CGFloat {
    let inset:CGFloat = count<5 ? CGFloat((5-count)/2) : 0
    return CGFloat(i)-first+inset
  }
}
struct ScrollState {
  var x:CGFloat=0
  var goal:CGFloat=0,v:CGFloat=0
  var limit:CGFloat=0
  var cyclic=false
  func bounded(_ value:CGFloat)->CGFloat {cyclic ? value:clamp(value,0,limit)}
  func canonical(_ value:CGFloat)->CGFloat {
    guard cyclic,limit>=1 else{return clamp(value,0,limit)}
    return value-floor(value/(limit+1))*(limit+1)
  }
  var active:Bool {x != goal || v != 0}
  mutating func jump(_ to:CGFloat) {
    goal=bounded(to);x=goal;v=0
  }
  mutating func aim(_ to:CGFloat,reduce:Bool) {
    goal=bounded(to)
    if reduce {jump(goal.rounded())}
  }
  mutating func tick(_ dt:Double,omega:CGFloat) {
    guard active else{return}
    let t=CGFloat(min(0.06,max(0,dt))), decay=exp(-omega*t)
    let z=x-goal, k=v+omega*z
    x=bounded(goal+(z+k*t)*decay)
    v=(v-omega*k*t)*decay
    if abs(x-goal)<0.00025 && abs(v)<0.01 {jump(goal)}
  }
}
