import PDFKit
print(PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))?.string ?? "NO PDF")
