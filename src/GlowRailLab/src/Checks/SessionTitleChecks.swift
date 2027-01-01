import AppKit

func verifySessionTitles(_ check: (Bool,String) -> Void) {
    let base = String(repeating:"同名分支 English ", count:8)
    let font = NSFont.systemFont(ofSize:19, weight:.semibold)
    func width(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes:[.font:font]).width
    }
    for ending in ["","（注释）","(2) 继续","（）","（7)","(-3)","(3.2)","（2 3）"] {
        let title = base + ending
        check(SessionTitle.fit(title,width:120,font:font) == title, "ordinary titles retain native tail truncation")
    }
    let short = "新任务（1）"
    check(SessionTitle.fit(short,width:width(short),font:font) == short, "short title unchanged")
    check(CardContent.sessionTitle("标题\n正文（23）") == "标题" &&
          CardContent.sessionTitle("标题<think>内容（23）</think>") == "标题", "ignore hidden and later lines")
    for boundary in [512,1024,4096] {
        let first = String(repeating:"a",count:boundary-3) + "（8）"
        let continued = first + "第二部分"
        let numbered = continued + "（12）"
        let title = CardContent.sessionTitle(continued) ?? ""
        check(title == continued && SessionTitle.fit(title,width:227,font:font) == title,
              "a length cap cannot create a false branch suffix")
        let visible = CardContent.sessionTitle(numbered + "<analysis>（9）</analysis>\n下一行（4）") ?? ""
        check(visible == numbered && SessionTitle.fit(visible,width:227,font:font).hasSuffix("…（12）"),
              "long visible first line retains its actual number")
        check(CardContent.sessionTitle(continued + "<think>内部内容（9）") == continued,
              "a long unclosed internal tag never supplies a number")
    }

    for suffix in ["（2）","(12)","（１２）","(1234)"] {
        for first in ["中文","Review","👩🏽‍💻","e\u{301}","🇨🇳"] {
            let name = first + base + suffix
            for w: CGFloat in [0,4,width(suffix)-1,width(suffix),width(suffix)+2,153,227,245,311,345,377] {
                let text = SessionTitle.fit(name,width:w,font:font)
                check(width(text) <= w, "numbered title fits measured width")
                if w < width(suffix) {
                    check(text.isEmpty || text == "…", "never display a partial number")
                } else {
                    check(text.hasSuffix(suffix), "preserve branch number at narrow widths")
                    if w >= 153 {
                        check(text.hasPrefix(first) && text.contains("…"), "retain prefix and composed characters")
                    }
                }
            }
        }
    }
    let now = Date()
    let name = String(repeating:"同名",count:290) + "👩🏽‍💻标记" + base + "末尾（12）"
    let message = String(repeating:"回复",count:30) + "（7）"
    var row = AgentSession(provider:.codex,id:"fork",client:.desktop,title:name,cwd:"/fixture/project",
        turnID:"turn",phase:.completed,message:message,read:.read,started:nil,updated:now).row(now:now)
    row.project = ProjectBinding(path:"/fixture/project",name:"足够长的项目标签会压缩标题区",
                                 agent:row.agent,managers:[],kettuID:nil)
    let layout = PreviewLayout(row,liveMode:true,folderLink:row.folder)
    check(layout.visibleTitle.hasPrefix("同名") && layout.visibleTitle.hasSuffix("…（12）") &&
          width(layout.visibleTitle) <= layout.titleWidth, "preview reserves the project badge")
    check(row.title == name && row.live?.nativeID == "fork" && row.live?.turnID == "turn" &&
          SessionPreferences().recentRows(in:[row],query:"标记") == [row],
          "hidden text remains searchable and jump identity is unchanged")
    let (normal,body) = FolderPage.rowText(row,titleWidth:230,detailWidth:210,focus:nil)
    check(normal.hasSuffix("…（12）") && body.hasSuffix(message), "project title only, never abbreviate reply as title")
    guard let task = CollaborationTask(manager:.kettu,id:"fixture",title:"多人任务") else {
        check(false,"synthetic task"); return
    }
    var member = row
    member.project = ProjectBinding(path:"/fixture",name:"项目",agent:"Codex",managers:[.kettu],kettuID:nil,
        tasks:[TaskParticipation(task:task,role:"执行者",order:1,executions:3)])
    let (role,line) = FolderPage.rowText(member,titleWidth:230,detailWidth:210,focus:nil)
    check(role == "执行者" && line.contains("3 次执行") && line.hasSuffix("…（12）"), "second-line title keeps branch")
    let shared = SearchFocus(term:"特征",hit:nil,index:0,count:0,fragments:false)
    let history = SearchFocus(term:"特征",hit:HistoryHit(key:"old",question:nil,reply:"历史特征",date:nil),
                             index:0,count:1,fragments:false)
    for tag in ["（1）","（2）"] {
        var taskRow = AgentSession(provider:.codex,id:tag,client:.desktop,title:base+"特征"+base+tag,cwd:"",
            turnID:"turn",phase:.question,message:"特征相同",read:.unknown,started:nil,updated:now).row(now:now)
        taskRow.project = member.project
        let current = FolderPage.rowText(taskRow,titleWidth:230,detailWidth:210,focus:shared)
        let older = FolderPage.rowText(taskRow,titleWidth:230,detailWidth:210,focus:history)
        check(current.0 == role && current.1.contains("特征") && current.1.hasSuffix(tag) && older.1 == "历史特征",
              "matching message cannot obscure numbered task title, selected history remains readable")
    }
    for term in ["👩🏽‍💻标记","末尾（12）","（12）","English"] {
        let focus = SearchFocus(term:term,hit:nil,index:0,count:0,fragments:false)
        let preview = PreviewLayout(row,liveMode:true,focus:focus)
        let main = FolderPage.rowText(row,titleWidth:230,detailWidth:210,focus:focus)
        let secondary = FolderPage.rowText(member,titleWidth:230,detailWidth:210,focus:focus)
        for text in [preview.visibleTitle, main.0, secondary.1] {
            let ranges = SearchInk.ranges(text,term:term)
            check(text.hasSuffix("（12）") && !ranges.isEmpty &&
                  ranges.allSatisfy { (text as NSString).substring(with:$0) == term },
                  "search hit and UTF-16 highlighting survive middle truncation")
        }
    }
    print("PASS numbered titles, search highlights and project role lines")
}
