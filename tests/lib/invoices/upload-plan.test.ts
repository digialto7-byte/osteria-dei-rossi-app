import { describe, expect, it } from "vitest";
import { planUpload } from "@/lib/invoices/upload-plan";

const file = (name: string, size = 10) => new File([new Uint8Array(size)], name);
const MAX = 100;

// Home-menu cleanup (founder 2026-11-29): one picker for every invoice file; this helper chooses the endpoint each file goes to.
describe("planUpload", () => {
  it("does nothing for no file", () => {
    expect(planUpload([], MAX)).toEqual({ kind: "none" });
  });

  it.each(["f.pdf", "f.jpg", "f.JPEG", "f.png", "f.heic", "f.heif", "f.xml", "f.XML.P7M", "f.p7m"])(
    "sends the single file %s to POST /api/invoices",
    (name) => {
      const picked = file(name);
      expect(planUpload([picked], MAX)).toEqual({
        kind: "invoice",
        endpoint: "/api/invoices",
        file: picked,
      });
    },
  );

  it("sends a single .zip to POST /api/invoices/import", () => {
    const picked = file("ade.zip");
    expect(planUpload([picked], MAX)).toEqual({
      kind: "import",
      endpoint: "/api/invoices/import",
      files: [picked],
    });
  });

  it("sends several .xml, .p7m and .zip files together to POST /api/invoices/import", () => {
    const picked = [file("a.xml"), file("b.xml.p7m"), file("c.zip")];
    expect(planUpload(picked, MAX)).toEqual({
      kind: "import",
      endpoint: "/api/invoices/import",
      files: picked,
    });
  });

  it("refuses several files when one is a PDF or a photo: they go one at a time", () => {
    expect(planUpload([file("a.xml"), file("b.pdf")], MAX)).toEqual({
      kind: "error",
      code: "oneDocumentAtATime",
    });
    expect(planUpload([file("a.jpg"), file("b.jpg")], MAX)).toEqual({
      kind: "error",
      code: "oneDocumentAtATime",
    });
  });

  it("refuses an import batch above the size limit as a whole", () => {
    expect(planUpload([file("a.xml", 60), file("b.xml", 60)], MAX)).toEqual({
      kind: "error",
      code: "tooBig",
    });
    expect(planUpload([file("a.xml", 50), file("b.xml", 50)], MAX).kind).toBe("import");
  });

  it("leaves the size of a single file to the page (a photo is re-encoded first)", () => {
    expect(planUpload([file("a.pdf", 500)], MAX).kind).toBe("invoice");
  });
});
