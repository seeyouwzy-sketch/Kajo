import WebKit
import AppKit

let app=NSApplication.shared
app.setActivationPolicy(.accessory)
let cfg=WKWebViewConfiguration()
cfg.websiteDataStore = .nonPersistent()
let renderer=WKWebView(frame:.init(x:0,y:0,width:144,height:144),configuration:cfg)
let files=["codex","workbuddy","trae","antigravity","minimax","kimi","kimi-dark"]
func render(_ i:Int){
  if i==files.count {exit(0)}
  let key=files[i]
  let base=key=="kimi-dark" ? "kimi":key
  var svg=try! String(contentsOfFile:"artwork/"+base+".svg",encoding:.utf8)
  svg=svg.replacingOccurrences(of:"1em",with:"144").replacingOccurrences(of:"currentColor",with:key=="kimi-dark" ? "#f7faff":"#162339")
  // Keep the original vector contours. Use only the product symbol, without the app tile.
  if key=="codex" {
    let a=svg.range(of:"<path")!.lowerBound,b=svg.range(of:"</path>")!.upperBound
    svg.removeSubrange(a..<b)
    svg=svg.replacingOccurrences(of:"0 0 24 24",with:"2.8 2.8 18.4 18.4")
  }
  if key=="workbuddy" {
    let a=svg.range(of:"<g clip-path")!.lowerBound,b=svg.range(of:"<path d=\"M18.456")!.lowerBound
    svg.removeSubrange(a..<b)
    svg=svg.replacingOccurrences(of:"</g></g><defs>",with:"<defs>")
      .replacingOccurrences(of:"0 0 24 24",with:"0 0 32 32")
      .replacingOccurrences(of:"fill=\"url(#lobe-icons-work-buddy-4",with:"fill=\"url(#lobe-icons-work-buddy-2")
      .replacingOccurrences(of:"fill=\"#fff\"",with:"fill=\"#01c886\"")
  }
  renderer.callAsyncJavaScript("""
    let im=new Image();im.src='data:image/svg+xml;base64,'+data;
    await im.decode();
    const canvas=document.createElement('canvas');canvas.width=canvas.height=144;
    canvas.getContext('2d').drawImage(im,0,0,144,144);
    return canvas.toDataURL().split(',')[1]
    """,arguments:["data":Data(svg.utf8).base64EncodedString()],in:nil,in:.page){r in
    guard case .success(let result)=r,let b64=result as? String,let png=Data(base64Encoded:b64) else{print(r);exit(3)}
    try! png.write(to:URL(fileURLWithPath:"marks/"+key+".png"))
    print(key,png.count)
    render(i+1)
  }
}
DispatchQueue.main.async{render(0)}
DispatchQueue.main.asyncAfter(deadline:.now()+12){exit(1)}
app.run()
