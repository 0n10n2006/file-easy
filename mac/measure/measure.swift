import Quartz
// Temporary: how much do macOS' own ways to shrink a PDF save?
let url = URL(fileURLWithPath: CommandLine.arguments[1]), out = URL(fileURLWithPath: NSTemporaryDirectory() + "measure.pdf")
let size = { (u: URL) in ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int) ?? 0 }
func links(_ p: PDFDocument) -> Int { (0..<p.pageCount).reduce(0) { $0 + p.page(at: $1)!.annotations.count } }
func images(_ p: PDFDocument) -> String {
    var found = ""
    for i in 0..<p.pageCount {
        var res: CGPDFDictionaryRef?, x: CGPDFDictionaryRef?
        guard let d = p.page(at: i)?.pageRef?.dictionary, CGPDFDictionaryGetDictionary(d, "Resources", &res), CGPDFDictionaryGetDictionary(res!, "XObject", &x) else { continue }
        CGPDFDictionaryApplyBlock(x!, { _, o, _ in
            var s: CGPDFStreamRef?, w = 0, h = 0, f = CGPDFDataFormat.raw
            if CGPDFObjectGetValue(o, .stream, &s) { let sd = CGPDFStreamGetDictionary(s!)!; CGPDFDictionaryGetInteger(sd, "Width", &w); CGPDFDictionaryGetInteger(sd, "Height", &h)
                let data = CGPDFStreamCopyData(s!, &f); found += " \(w)x\(h) format \(f.rawValue) \(CFDataGetLength(data!));" }
            return true
        }, nil)
    }
    return found
}
let doc = PDFDocument(url: url)!
print("original", size(url), "links", links(doc), images(doc))
func attempt(_ name: String, _ o: [PDFDocumentWriteOption: Any]) {
    try? FileManager.default.removeItem(at: out)
    let ok = PDFDocument(url: url)!.write(to: out, withOptions: o)
    if let p = PDFDocument(url: out) { print(name, ok, size(out), "links", links(p), images(p)) } else { print(name, ok, "nothing") }
}
attempt("jpeg", [.saveImagesAsJPEGOption: true])
attempt("screen", [.optimizeImagesForScreenOption: true])
attempt("both", [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true])
let filter: [String: Any] = ["Domains": ["Applications": true], "Name": "FileEasy", "FilterType": 1, "FilterData": ["ColorSettings": ["ImageSettings":
    ["Compression Quality": 0.0, "ImageCompression": "ImageJPEGCompress", "ImageScaleSettings": ["ImageResolution": 200, "ImageScaleFactor": 0, "ImageScaleInterpolate": 3, "ImageSizeMax": 0, "ImageSizeMin": 0]]]]]
let file = URL(fileURLWithPath: NSTemporaryDirectory() + "measure.qfilter")
for q in [0.0, 0.25, 0.5] {
    var f = filter, data = f["FilterData"] as! [String: Any], c = data["ColorSettings"] as! [String: Any], i = c["ImageSettings"] as! [String: Any]
    i["Compression Quality"] = q; c["ImageSettings"] = i; data["ColorSettings"] = c; f["FilterData"] = data
    try! PropertyListSerialization.data(fromPropertyList: f, format: .xml, options: 0).write(to: file)
    if let quartz = QuartzFilter(url: file) { attempt("filter \(q)", [PDFDocumentWriteOption(rawValue: "QuartzFilter"): quartz]) } else { print("no filter") }
}
