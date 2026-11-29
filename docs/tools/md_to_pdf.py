"""
md_to_pdf.py - renders the Markdown deliverables in docs/ to PDF (D.4.4, D.4.5).

    python docs/tools/md_to_pdf.py

Writes docs/deliverables/D4.4_Deployment_Document.pdf and docs/deliverables/D4.5_User_Guide.pdf.
Supports the Markdown used in those files: headings, paragraphs, bullet and numbered lists,
pipe tables, fenced code blocks, images with a caption line, **bold**, *italic* and `code`.
Requires reportlab and pillow (pip install reportlab pillow). The GitHub Actions workflow
.github/workflows/docs.yml runs it whenever a document changes.
"""
import re, sys, os
from reportlab.lib.pagesizes import letter
from reportlab.platypus import SimpleDocTemplate, Paragraph, Spacer, Table, TableStyle, Image, Preformatted, KeepTogether
from reportlab.lib.styles import getSampleStyleSheet, ParagraphStyle
from reportlab.lib import colors
from reportlab.lib.units import inch
from PIL import Image as PILImage

ACC = colors.HexColor("#7a2b55"); INK = colors.HexColor("#1b1d24"); MUTE = colors.HexColor("#5b6070")
LINE = colors.HexColor("#dcdfe6"); HEAD = colors.HexColor("#eef0f4")
ss = getSampleStyleSheet()
T = ParagraphStyle("T", parent=ss["Heading1"], fontName="Helvetica-Bold", fontSize=20, textColor=INK, spaceAfter=8)
H1 = ParagraphStyle("H1", parent=ss["Heading1"], fontName="Helvetica-Bold", fontSize=14, textColor=ACC, spaceBefore=12, spaceAfter=6)
H2 = ParagraphStyle("H2", parent=ss["Heading2"], fontName="Helvetica-Bold", fontSize=11, textColor=INK, spaceBefore=8, spaceAfter=4)
B = ParagraphStyle("B", parent=ss["BodyText"], fontName="Helvetica", fontSize=9.5, leading=13, textColor=INK, spaceAfter=5)
CAP = ParagraphStyle("CAP", parent=B, fontName="Helvetica-Oblique", fontSize=8.5, textColor=MUTE, spaceAfter=8)
SM = ParagraphStyle("SM", parent=B, fontSize=8, leading=10.2, spaceAfter=0)
SMB = ParagraphStyle("SMB", parent=SM, fontName="Helvetica-Bold")
CODE = ParagraphStyle("CODE", parent=B, fontName="Courier", fontSize=7.8, leading=10, backColor=HEAD, borderPadding=6, spaceBefore=3, spaceAfter=9)
BUL = ParagraphStyle("BUL", parent=B, leftIndent=14, bulletIndent=3, spaceAfter=3)
W = letter[0] - 1.5 * inch


def inline(t):
    t = t.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
    t = re.sub(r"`([^`]+)`", r"<font face='Courier'>\1</font>", t)
    t = re.sub(r"\*\*([^*]+)\*\*", r"<b>\1</b>", t)
    t = re.sub(r"(?<![\w*])\*([^*]+)\*(?!\w)", r"<i>\1</i>", t)
    t = re.sub(r"(https://[^\s<|)]+[^\s<|).,;])", r'<link href="\1" color="#7a2b55"><u>\1</u></link>', t)
    return t


def build(md_path, out_path, footer_label, title):
    base = os.path.dirname(md_path)
    lines = open(md_path, encoding="utf-8").read().split("\n")
    st, i = [], 0
    para = []

    def flush():
        if para:
            st.append(Paragraph(inline(" ".join(para)), B)); para.clear()

    while i < len(lines):
        ln = lines[i]
        if ln.startswith("```"):
            flush(); j = i + 1; buf = []
            while not lines[j].startswith("```"):
                buf.append(lines[j]); j += 1
            st.append(Preformatted("\n".join(buf), CODE)); i = j + 1; continue
        if ln.startswith("|"):
            flush(); rows = []
            while i < len(lines) and lines[i].startswith("|"):
                cells = [c.strip() for c in lines[i].strip().strip("|").split("|")]
                if not all(re.fullmatch(r":?-{3,}:?", c) for c in cells):
                    rows.append(cells)
                i += 1
            n = len(rows[0])
            lens = [max(len(re.sub(r"[`*]", "", r[k])) for r in rows) for k in range(n)]
            tot = sum(min(max(l, 13), 70) for l in lens)
            widths = [max(W * min(max(l, 13), 70) / tot, 0.085 * W) for l in lens]
            widths = [w_ * W / sum(widths) for w_ in widths]
            data = [[Paragraph(inline(c), SMB if r == 0 else SM) for c in row] for r, row in enumerate(rows)]
            t = Table(data, colWidths=widths, repeatRows=1)
            t.setStyle(TableStyle([("GRID", (0, 0), (-1, -1), 0.4, LINE), ("VALIGN", (0, 0), (-1, -1), "TOP"),
                                   ("BACKGROUND", (0, 0), (-1, 0), HEAD),
                                   ("LEFTPADDING", (0, 0), (-1, -1), 4), ("RIGHTPADDING", (0, 0), (-1, -1), 4),
                                   ("TOPPADDING", (0, 0), (-1, -1), 3), ("BOTTOMPADDING", (0, 0), (-1, -1), 3)]))
            st += [t, Spacer(1, 6)]; continue
        m = re.match(r"!\[[^\]]*\]\(([^)]+)\)", ln)
        if m:
            flush(); path = os.path.join(base, m.group(1)); w, h = PILImage.open(path).size
            iw = W * 0.9; ih = iw * h / w
            if ih > 4.6 * inch: ih = 4.6 * inch; iw = ih * w / h
            img = Image(path, width=iw, height=ih)
            cap = None
            if i + 2 < len(lines) and lines[i + 2].startswith("*") and not lines[i + 2].startswith("**"):
                cap = Paragraph(inline(lines[i + 2]), CAP); i += 2
            st.append(KeepTogether([img, cap] if cap else [img])); i += 1; continue
        if ln.startswith("# "):
            flush(); st.append(Paragraph(inline(ln[2:]), T))
        elif ln.startswith("## "):
            flush(); st.append(Paragraph(inline(ln[3:]), H1))
        elif ln.startswith("### "):
            flush(); st.append(Paragraph(inline(ln[4:]), H2))
        elif re.match(r"^- ", ln):
            flush(); st.append(Paragraph(inline(ln[2:]), BUL, bulletText="•"))
        elif re.match(r"^\d+\. ", ln):
            flush(); num, txt = ln.split(". ", 1); st.append(Paragraph(inline(txt), BUL, bulletText=num + "."))
        elif ln.strip() == "":
            flush()
        elif ln.startswith("**") and not para:
            st.append(Paragraph(inline(ln), B))
        else:
            para.append(ln.strip())
        i += 1
    flush()

    def footer(c, d):
        c.saveState(); c.setFont("Helvetica", 7.5); c.setFillColor(MUTE)
        c.drawString(0.75 * inch, 0.5 * inch, footer_label)
        c.drawRightString(letter[0] - 0.75 * inch, 0.5 * inch, f"Page {d.page}")
        c.restoreState()

    doc = SimpleDocTemplate(out_path, pagesize=letter, leftMargin=0.75 * inch, rightMargin=0.75 * inch,
                            topMargin=0.7 * inch, bottomMargin=0.75 * inch, title=title, author="BSMM 8730 Group 6")
    doc.build(st, onFirstPage=footer, onLaterPages=footer)


if __name__ == "__main__":
    DOCS = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    OUT = os.path.join(DOCS, "deliverables")
    os.makedirs(OUT, exist_ok=True)
    build(os.path.join(DOCS, "deployment_document.md"), os.path.join(OUT, "D4.4_Deployment_Document.pdf"),
          "BSMM 8730 · Group 6 · D.4.4 Deployment Document", "Group 6 – D.4.4 Deployment Document")
    build(os.path.join(DOCS, "user_guide.md"), os.path.join(OUT, "D4.5_User_Guide.pdf"),
          "BSMM 8730 · Group 6 · D.4.5 User Guide", "Group 6 – D.4.5 User Guide")
