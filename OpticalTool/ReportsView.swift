import SwiftUI
import UniformTypeIdentifiers

struct ReportsView: View {
    @ObservedObject var store: ReportStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.reports.isEmpty {
                    ContentUnavailableView {
                        Label("暂无报告", systemImage: "doc.text.magnifyingglass")
                    } description: {
                        Text("完成测量后将在此显示")
                    }
                } else {
                    List {
                        ForEach(store.reports) { report in
                            NavigationLink {
                                ReportDetailView(report: report, store: store)
                            } label: {
                                reportRow(report)
                            }
                        }
                        .onDelete { indexSet in
                            for i in indexSet {
                                store.delete(store.reports[i])
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("报告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !store.reports.isEmpty {
                        Menu {
                            Button {
                                exportCSV()
                            } label: {
                                Label("导出全部为 CSV", systemImage: "tablecells")
                            }
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        EditButton()
                    }
                }
            }
        }
    }

    private func reportRow(_ report: MeasurementReport) -> some View {
        HStack(spacing: 14) {
            if let img = UIImage(contentsOfFile: report.imageURL.path) {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 64, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.quaternary)
                    .frame(width: 64, height: 48)
                    .overlay {
                        Image(systemName: "eyeglasses")
                            .foregroundStyle(.secondary)
                    }
            }
            VStack(alignment: .leading, spacing: 4) {
                if !report.customerName.isEmpty {
                    Text(report.customerName)
                        .font(.headline)
                }
                Text("瞳距 PD：\(String(format: "%.1f", report.measurements.pupillaryDistance)) mm")
                    .font(report.customerName.isEmpty ? .subheadline.weight(.medium) : .subheadline)
                    .foregroundStyle(report.customerName.isEmpty ? .primary : .secondary)
                HStack(spacing: 8) {
                    Text(report.date, format: .dateTime.year().month().day())
                    Text(report.date, format: .dateTime.hour().minute())
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    private func exportCSV() {
        var csv = "日期,客户姓名,联系电话,总瞳距,左单眼瞳距,右单眼瞳距,左 H-Box,左 V-Box,左 ED,左瞳高,左前倾角,左面弯角,右 H-Box,右 V-Box,右 ED,右瞳高,右前倾角,右面弯角,鼻梁宽 DBL,镜架宽,备注\n"
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm"
        for r in store.reports {
            let m = r.measurements
            let le = m.leftEye
            let re = m.rightEye
            let row = [
                df.string(from: r.date),
                r.customerName.replacingOccurrences(of: ",", with: ";"),
                r.customerPhone,
                f(m.pupillaryDistance), f(le?.monoPD), f(re?.monoPD),
                f(le?.hBox), f(le?.vBox), f(le?.ed), f(le?.pupilHeight), f(le?.pantoscopicTilt), f(le?.faceFormAngle),
                f(re?.hBox), f(re?.vBox), f(re?.ed), f(re?.pupilHeight), f(re?.pantoscopicTilt), f(re?.faceFormAngle),
                f(m.dbl), f(m.frameWidth),
                r.notes.replacingOccurrences(of: ",", with: ";").replacingOccurrences(of: "\n", with: " ")
            ].joined(separator: ",")
            csv += row + "\n"
        }
        let url = ReportStore.reportsDirectory.appendingPathComponent("reports_export.csv")
        // Prepend UTF-8 BOM so Excel renders Chinese correctly.
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(csv.data(using: .utf8) ?? Data())
        try? data.write(to: url)
        let ac = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let root = scene.windows.first?.rootViewController {
            ac.popoverPresentationController?.sourceView = root.view
            ac.popoverPresentationController?.sourceRect = CGRect(x: root.view.bounds.midX, y: 0, width: 0, height: 0)
            var vc = root
            while let presented = vc.presentedViewController { vc = presented }
            vc.present(ac, animated: true)
        }
    }

    private func f(_ v: Float?) -> String {
        guard let v else { return "" }
        return String(format: "%.1f", v)
    }

    private func f(_ v: Float) -> String {
        String(format: "%.1f", v)
    }
}

struct ReportDetailView: View {
    @State var report: MeasurementReport
    let store: ReportStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            // Snapshot
            if let img = UIImage(contentsOfFile: report.imageURL.path) {
                Section {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }

            // Date
            Section {
                LabeledContent("测量时间") {
                    Text(report.date.formatted(date: .abbreviated, time: .shortened))
                        .foregroundStyle(.secondary)
                }
            }

            // Customer Info — native Form fields
            Section("客户信息") {
                LabeledContent("姓名") {
                    TextField("请输入姓名", text: $report.customerName)
                        .multilineTextAlignment(.trailing)
                        .textContentType(.name)
                }

                LabeledContent("电话") {
                    TextField("请输入电话", text: $report.customerPhone)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.phonePad)
                        .textContentType(.telephoneNumber)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("备注")
                        .foregroundStyle(.secondary)
                    TextField("可填写处方、镜片要求等", text: $report.notes, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(2...6)
                }
            }

            let m = report.measurements
            let unit = m.isCalibrated ? "mm" : "px"

            // Pupillary Distance
            Section("瞳距") {
                detailRow("总瞳距", value: m.pupillaryDistance, unit: unit)
                if let le = m.leftEye, let re = m.rightEye {
                    detailRow("左单眼瞳距", value: le.monoPD, unit: unit)
                    detailRow("右单眼瞳距", value: re.monoPD, unit: unit)
                }
            }

            if let le = m.leftEye {
                Section("左眼") { eyeDetail(le, unit: unit) }
            }
            if let re = m.rightEye {
                Section("右眼") { eyeDetail(re, unit: unit) }
            }

            Section("镜架") {
                if m.dbl > 0 { detailRow("鼻梁宽 DBL", value: m.dbl, unit: unit) }
                if m.frameWidth > 0 { detailRow("镜架总宽", value: m.frameWidth, unit: unit) }
                if abs(m.frameTilt) > 0.1 { detailRow("镜架倾斜角", value: m.frameTilt, unit: "°") }
            }

            Section {
                Button {
                    exportPDF()
                } label: {
                    Label("导出 PDF", systemImage: "doc.richtext")
                }

                Button(role: .destructive) {
                    store.delete(report)
                    dismiss()
                } label: {
                    Label("删除报告", systemImage: "trash")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(report.customerName.isEmpty ? "报告详情" : report.customerName)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            store.update(report)
        }
    }

    private func eyeDetail(_ eye: EyeMeasurement, unit: String) -> some View {
        Group {
            detailRow("H-Box（横）", value: eye.hBox, unit: unit)
            detailRow("V-Box（纵）", value: eye.vBox, unit: unit)
            detailRow("ED（有效直径）", value: eye.ed, unit: unit)
            detailRow("单眼瞳距", value: eye.monoPD, unit: unit)
            detailRow("瞳高", value: eye.pupilHeight, unit: unit)
            detailRow("前倾角", value: eye.pantoscopicTilt, unit: "°")
            detailRow("面弯角", value: eye.faceFormAngle, unit: "°")
        }
    }

    private func detailRow(_ label: String, value: Float, unit: String) -> some View {
        LabeledContent(label) {
            Text("\(String(format: "%.1f", value)) \(unit)")
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
    }

    private func exportPDF() {
        let m = report.measurements
        let unit = m.isCalibrated ? "mm" : "px"
        let pageW: CGFloat = 595, pageH: CGFloat = 842 // A4
        let margin: CGFloat = 40
        let bottomMargin: CGFloat = 32
        let contentW = pageW - margin * 2

        // Fonts (PingFang SC for Chinese)
        let titleFont       = UIFont(name: "PingFangSC-Semibold", size: 22) ?? UIFont.boldSystemFont(ofSize: 22)
        let sectionFont     = UIFont(name: "PingFangSC-Semibold", size: 14) ?? UIFont.boldSystemFont(ofSize: 14)
        let bodyFont        = UIFont(name: "PingFangSC-Regular",  size: 12) ?? UIFont.systemFont(ofSize: 12)
        let bodyBoldFont    = UIFont(name: "PingFangSC-Medium",   size: 12) ?? UIFont.boldSystemFont(ofSize: 12)

        let titleAttr:   [NSAttributedString.Key: Any] = [.font: titleFont,    .foregroundColor: UIColor.black]
        let sectionAttr: [NSAttributedString.Key: Any] = [.font: sectionFont,  .foregroundColor: UIColor.black]
        let bodyAttr:    [NSAttributedString.Key: Any] = [.font: bodyFont,     .foregroundColor: UIColor.darkGray]
        let boldAttr:    [NSAttributedString.Key: Any] = [.font: bodyBoldFont, .foregroundColor: UIColor.black]

        // Pre-measure how much vertical space the bottom (text) sections will
        // consume so we can shrink the snapshot image to fit the remainder.
        let lineH: CGFloat = 18
        let titleH: CGFloat = 20
        var bottomTextH: CGFloat = 12 // separator gap
        bottomTextH += titleH + lineH       // PD section title + total PD row
        if m.leftEye  != nil { bottomTextH += lineH }
        if m.rightEye != nil { bottomTextH += lineH }
        bottomTextH += 8
        if m.leftEye  != nil { bottomTextH += titleH + lineH * 6 + 8 }
        if m.rightEye != nil { bottomTextH += titleH + lineH * 6 + 8 }
        bottomTextH += titleH                          // 镜架 section title
        if m.dbl        > 0 { bottomTextH += lineH }
        if m.frameWidth > 0 { bottomTextH += lineH }

        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: pageW, height: pageH))
        let data = renderer.pdfData { ctx in
            ctx.beginPage()
            var y: CGFloat = margin

            // ---------- Header row: title (left) + small logo card (right) ----------
            let titleStr = "LensRuler 测量报告" as NSString
            let titleSize = titleStr.size(withAttributes: titleAttr)

            var headerH = titleSize.height
            var logoCard: (rect: CGRect, logoRect: CGRect, image: UIImage)?
            if let logo = UIImage(named: "logo") ?? (Bundle.main.path(forResource: "logo", ofType: "png").flatMap { UIImage(contentsOfFile: $0) }) {
                let logoH: CGFloat = 28
                let logoW = logoH / logo.size.height * logo.size.width
                let pad: CGFloat = 6
                let cardW = logoW + pad * 2
                let cardH = logoH + pad * 2
                headerH = max(headerH, cardH)
                let cardX = pageW - margin - cardW
                let cardY = y + (headerH - cardH) / 2
                logoCard = (
                    rect: CGRect(x: cardX, y: cardY, width: cardW, height: cardH),
                    logoRect: CGRect(x: cardX + pad, y: cardY + pad, width: logoW, height: logoH),
                    image: logo
                )
            }

            // Draw title vertically centered in the header row
            let titleY = y + (headerH - titleSize.height) / 2
            titleStr.draw(at: CGPoint(x: margin, y: titleY), withAttributes: titleAttr)

            if let card = logoCard {
                let path = UIBezierPath(roundedRect: card.rect, cornerRadius: 6)
                UIColor(red: 0.13, green: 0.14, blue: 0.18, alpha: 1.0).setFill()
                path.fill()
                card.image.draw(in: card.logoRect)
            }
            y += headerH + 18

            // ---------- Customer info ----------
            if !report.customerName.isEmpty {
                drawLine("客户：\(report.customerName)", at: &y, x: margin, attr: boldAttr)
            }
            if !report.customerPhone.isEmpty {
                drawLine("电话：\(report.customerPhone)", at: &y, x: margin, attr: bodyAttr)
            }
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd HH:mm"
            drawLine("时间：\(df.string(from: report.date))", at: &y, x: margin, attr: bodyAttr)
            if !report.notes.isEmpty {
                drawLine("备注：\(report.notes)", at: &y, x: margin, attr: bodyAttr)
            }
            y += 10

            // ---------- Snapshot (centered, sized to fit remaining space) ----------
            if let img = UIImage(contentsOfFile: report.imageURL.path) {
                let imgGap: CGFloat = 14
                let availableForImg = pageH - bottomMargin - y - bottomTextH - imgGap
                let aspect = img.size.width / img.size.height // landscape > 1
                // Bound image height to a sensible range so the layout stays
                // visually balanced across reports of different content size.
                var imgH = max(80, min(availableForImg, 280))
                var imgW = imgH * aspect
                if imgW > contentW {
                    imgW = contentW
                    imgH = imgW / aspect
                }
                let imgX = (pageW - imgW) / 2 // center horizontally
                img.draw(in: CGRect(x: imgX, y: y, width: imgW, height: imgH))
                y += imgH + imgGap
            }

            // ---------- Separator ----------
            ctx.cgContext.setStrokeColor(UIColor.lightGray.cgColor)
            ctx.cgContext.setLineWidth(0.5)
            ctx.cgContext.move(to: CGPoint(x: margin, y: y))
            ctx.cgContext.addLine(to: CGPoint(x: pageW - margin, y: y))
            ctx.cgContext.strokePath()
            y += 12

            // ---------- PD ----------
            drawLine("瞳距 PD", at: &y, x: margin, attr: sectionAttr)
            drawRow("总瞳距", value: m.pupillaryDistance, unit: unit, at: &y, x: margin, width: contentW, bodyAttr: bodyAttr, boldAttr: boldAttr)
            if let le = m.leftEye {
                drawRow("左单眼瞳距", value: le.monoPD, unit: unit, at: &y, x: margin, width: contentW, bodyAttr: bodyAttr, boldAttr: boldAttr)
            }
            if let re = m.rightEye {
                drawRow("右单眼瞳距", value: re.monoPD, unit: unit, at: &y, x: margin, width: contentW, bodyAttr: bodyAttr, boldAttr: boldAttr)
            }
            y += 8

            func drawEyeSection(_ label: String, _ eye: EyeMeasurement) {
                drawLine(label, at: &y, x: margin, attr: sectionAttr)
                for (name, val, u) in [
                    ("H-Box（横）", eye.hBox, unit),
                    ("V-Box（纵）", eye.vBox, unit),
                    ("ED 有效直径", eye.ed, unit),
                    ("瞳高", eye.pupilHeight, unit),
                    ("前倾角", eye.pantoscopicTilt, "°"),
                    ("面弯角", eye.faceFormAngle, "°")
                ] {
                    drawRow(name, value: val, unit: u, at: &y, x: margin, width: contentW, bodyAttr: bodyAttr, boldAttr: boldAttr)
                }
                y += 8
            }

            if let le = m.leftEye  { drawEyeSection("左眼", le) }
            if let re = m.rightEye { drawEyeSection("右眼", re) }

            drawLine("镜架", at: &y, x: margin, attr: sectionAttr)
            if m.dbl        > 0 { drawRow("鼻梁宽 DBL", value: m.dbl,        unit: unit, at: &y, x: margin, width: contentW, bodyAttr: bodyAttr, boldAttr: boldAttr) }
            if m.frameWidth > 0 { drawRow("镜架总宽",   value: m.frameWidth, unit: unit, at: &y, x: margin, width: contentW, bodyAttr: bodyAttr, boldAttr: boldAttr) }
        }

        let url = ReportStore.reportsDirectory.appendingPathComponent("\(report.id).pdf")
        try? data.write(to: url)

        let ac = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
           let root = scene.windows.first?.rootViewController {
            ac.popoverPresentationController?.sourceView = root.view
            ac.popoverPresentationController?.sourceRect = CGRect(x: root.view.bounds.midX, y: 0, width: 0, height: 0)
            var vc = root
            while let presented = vc.presentedViewController { vc = presented }
            vc.present(ac, animated: true)
        }
    }

    private func drawLine(_ text: String, at y: inout CGFloat, x: CGFloat, attr: [NSAttributedString.Key: Any]) {
        (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attr)
        y += 20
    }

    private func drawRow(_ label: String, value: Float, unit: String, at y: inout CGFloat, x: CGFloat, width: CGFloat,
                          bodyAttr: [NSAttributedString.Key: Any], boldAttr: [NSAttributedString.Key: Any]) {
        (label as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: bodyAttr)
        let valStr = "\(String(format: "%.1f", value)) \(unit)"
        let valSize = (valStr as NSString).size(withAttributes: boldAttr)
        (valStr as NSString).draw(at: CGPoint(x: x + width - valSize.width, y: y), withAttributes: boldAttr)
        y += 18
    }
}
