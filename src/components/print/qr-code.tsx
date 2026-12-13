import { qrPath } from "@/lib/printing/qr";

/** A QR code as inline SVG, `sizeCss` wide and high (a scaled mm from pm()). crispEdges: no anti-aliased module edges at 300 dpi. */
export function QrCode({ text, sizeCss, label }: { text: string; sizeCss: string; label: string }) {
  const { size, d } = qrPath(text);
  return (
    <svg
      role="img"
      aria-label={label}
      data-testid="qr-code"
      data-qr-text={text}
      viewBox={`0 0 ${size} ${size}`}
      width={sizeCss}
      height={sizeCss}
      shapeRendering="crispEdges"
      style={{ width: sizeCss, height: sizeCss, display: "block", flex: "none" }}
    >
      <rect width={size} height={size} fill="#fff" />
      <path d={d} fill="#000" />
    </svg>
  );
}
