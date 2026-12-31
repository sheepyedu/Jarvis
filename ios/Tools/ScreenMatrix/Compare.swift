import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Build before/after contact sheets from the compressed, hashed simulator evidence.
// Count the longest contiguous saturated-blue run in logical points for the three decision pages.
let before = URL(fileURLWithPath:CommandLine.arguments[1])
let after = URL(fileURLWithPath:CommandLine.arguments[2])
let rgb = CGColorSpaceCreateDeviceRGB()
let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, 20, nil)
let navigation = CommandLine.arguments.contains("--navigation")
let roles = navigation ? ["MemoraX Work","Work","记忆","设置"] : ["Work 审批","同步冲突","延迟操作"]
var metrics = ["case\tappearance\tbefore_pt\tafter_pt"]
func blueSpan(_ image:CGImage) -> Int {
    let width=402,height=874
    var data=[UInt8](repeating:0,count:width*height*4)
    data.withUnsafeMutableBytes { buffer in
        let context = CGContext(data:buffer.baseAddress,width:width,height:height,bitsPerComponent:8,bytesPerRow:4*width,
                                space:rgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
    }
    var longest=0
    for y in 20..<(height-60) {
        var count=0
        for x in 0..<width {
            let i = 4*(y*width+x)
            let r=Int(data[i]),g=Int(data[i+1]),b=Int(data[i+2])
            if b>116 && b-r>56 && b-g>35 && g<180 {
                count+=1
                longest=max(longest,count)
            } else { count=0 }
        }
    }
    return longest
}
let sceneIDs = navigation
    ? [("dark",[82,89,92,96]),("light",[14,21,24,28])]
    : [("dark",[90,99,100]),("light",[22,31,32])]
let canvasWidth = roles.count * 426 + 12
for (style,ids) in sceneIDs {
    let canvas=CGContext(data:nil,width:canvasWidth,height:1900,bitsPerComponent:8,bytesPerRow:0,space:rgb,
                         bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    let dark=style=="dark"
    canvas.setFillColor(gray:dark ? 0.075 : 0.94,alpha:1)
    canvas.fill(CGRect(x:0,y:0,width:canvasWidth,height:1900))
    for (column,i) in ids.enumerated() {
        let id=String(format:"IPH-%03d",i)
        var spans=[Int]()
        for (row,dir) in [before,after].enumerated() {
            let url=dir.appendingPathComponent("frames/"+id+".jpg")
            let source=CGImageSourceCreateWithURL(url as CFURL,nil)!
            let image=CGImageSourceCreateImageAtIndex(source,0,nil)!
            spans.append(blueSpan(image))
            let x=column*426+18, y=(1-row)*945+15
            canvas.saveGState()
            let box=CGRect(x:x,y:y,width:402,height:874)
            canvas.addPath(CGPath(roundedRect:box,cornerWidth:26,cornerHeight:26,transform:nil))
            canvas.clip()
            canvas.draw(image,in:box)
            canvas.restoreGState()
            let label=(row==0 ? "调整前" : "调整后") + "   ·   " + roles[column] + "   " + id
            let attr=NSAttributedString(string:label,attributes:[
                .init(kCTFontAttributeName as String):font,
                .init(kCTForegroundColorAttributeName as String):CGColor(gray:dark ? 0.94 : 0.18,alpha:1)])
            canvas.textPosition=CGPoint(x:x+6,y:y+894)
            CTLineDraw(CTLineCreateWithAttributedString(attr),canvas)
        }
        metrics.append("\(id)\t\(style)\t\(spans[0])\t\(spans[1])")
    }
    let target=after.appendingPathComponent((navigation ? "navigation-" : "compare-")+style+".jpg")
    let output=CGImageDestinationCreateWithURL(target as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
    CGImageDestinationAddImage(output,canvas.makeImage()!,[kCGImageDestinationLossyCompressionQuality:0.89] as CFDictionary)
    precondition(CGImageDestinationFinalize(output))
}
let table=metrics.joined(separator:"\n")+"\n"
if !navigation {
    try table.write(to:after.appendingPathComponent("blue-spans.tsv"),atomically:true,encoding:.utf8)
    print(table)
}
