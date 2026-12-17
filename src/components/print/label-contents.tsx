import type { ReactNode } from "react";
import { pm } from "@/lib/printing/sheet";
import { QrCode } from "./qr-code";

// What goes on a 62 mm label (plan 2026-12-13 §3). Sizes in scaled mm only (pm), black on white, so the preview and the printed page are the
// same box. No euro value anywhere: the inputs are the label reads, which carry none.

const PAD_MM = 2.5;

function Line({
  children,
  sizeMm,
  bold = false,
  clamp,
}: {
  children: ReactNode;
  sizeMm: number;
  bold?: boolean;
  clamp?: number;
}) {
  return (
    <p
      style={{
        margin: 0,
        fontSize: pm(sizeMm),
        lineHeight: 1.15,
        fontWeight: bold ? 700 : 400,
        overflowWrap: "anywhere",
        ...(clamp
          ? {
              display: "-webkit-box",
              WebkitLineClamp: clamp,
              WebkitBoxOrient: "vertical" as const,
              overflow: "hidden",
            }
          : {}),
      }}
    >
      {children}
    </p>
  );
}

/** The QR side of a label: at most 20 mm (a 0.6 mm module for a batch URL, easy for a phone camera), never taller than the label minus its padding. */
export function qrSideMm(lengthMm: number): number {
  return Math.min(20, lengthMm - 2 * PAD_MM);
}

/**
 * A batch label: the recipe (bold, at most two lines), then produced, use-by (bold), portions, lot and operator; the QR on the right opens the
 * batch in the app. `lines` are labelLines() of the batch, in that order.
 */
export function BatchLabelContent({
  lines,
  qrText,
  qrLabel,
  lengthMm,
}: {
  lines: string[];
  qrText: string;
  qrLabel: string;
  lengthMm: number;
}) {
  // labelLines order: recipe, produced, use-by, portions, lot, operator, [split from]. Printed with the use-by and the lot (traceability) first, so
  // a label that is too short loses the least important lines; the preview warns when anything does not fit.
  const [name, produced, useBy, portions, lot, operator, ...extra] = lines;
  const rest = [lot, portions, operator, produced, ...extra].filter((line): line is string =>
    Boolean(line),
  );
  return (
    <div
      style={{
        display: "flex",
        gap: pm(2),
        padding: pm(PAD_MM),
        height: "100%",
        boxSizing: "border-box",
      }}
    >
      <div style={{ display: "flex", flexDirection: "column", gap: pm(0.6), minWidth: 0, flex: 1 }}>
        <Line sizeMm={4} bold clamp={2}>
          {name}
        </Line>
        <Line sizeMm={3.1} bold>
          {useBy}
        </Line>
        {rest.map((line, index) => (
          <Line key={index} sizeMm={2.7} bold={index === 0}>
            {line}
          </Line>
        ))}
      </div>
      <QrCode text={qrText} sizeCss={pm(qrSideMm(lengthMm))} label={qrLabel} />
    </div>
  );
}

/** A decant label: the ingredient (bold), then received, the supplier's expiry, the supplier's lot and the supplier. No QR yet (M30). */
export function DecantLabelContent({ lines }: { lines: string[] }) {
  const [name, ...rest] = lines;
  return (
    <div
      style={{
        display: "flex",
        flexDirection: "column",
        gap: pm(0.8),
        padding: pm(PAD_MM),
        height: "100%",
        boxSizing: "border-box",
      }}
    >
      <Line sizeMm={4.2} bold clamp={2}>
        {name}
      </Line>
      {rest.map((line, index) => (
        <Line key={index} sizeMm={3.2}>
          {line}
        </Line>
      ))}
    </div>
  );
}

/** The test print: a frame 1 mm inside the page edge, a 50 mm ruler with a tick every 10 mm, a 40 × 20 mm box and a sample QR. */
export function TestPrintContent({
  caption,
  rulerLabel,
  boxLabel,
  qrText,
  qrLabel,
}: {
  caption: string;
  rulerLabel: string;
  boxLabel: string;
  qrText: string;
  qrLabel: string;
}) {
  const ink = "#000";
  return (
    <div style={{ position: "relative", height: "100%", boxSizing: "border-box", padding: pm(2) }}>
      <div
        data-testid="test-frame"
        style={{
          position: "absolute",
          inset: pm(1),
          border: `${pm(0.2)} dashed ${ink}`,
          pointerEvents: "none",
        }}
      />
      <Line sizeMm={2.6} bold>
        {caption}
      </Line>
      <div
        style={{ marginTop: pm(1.5), position: "relative", width: pm(50), height: pm(5) }}
        data-testid="test-ruler"
      >
        <div
          style={{
            position: "absolute",
            left: 0,
            top: pm(2),
            width: pm(50),
            height: pm(0.4),
            background: ink,
          }}
        />
        {[0, 10, 20, 30, 40, 50].map((mm) => (
          <div
            key={mm}
            style={{
              position: "absolute",
              left: `calc(var(--pmm) * ${mm} - var(--pmm) * 0.15)`,
              top: 0,
              width: pm(0.3),
              height: pm(4.4),
              background: ink,
            }}
          />
        ))}
      </div>
      <Line sizeMm={2.4}>{rulerLabel}</Line>
      <div style={{ display: "flex", gap: pm(2), marginTop: pm(1.5), alignItems: "flex-start" }}>
        <div
          data-testid="test-box"
          style={{
            width: pm(40),
            height: pm(20),
            border: `${pm(0.3)} solid ${ink}`,
            boxSizing: "border-box",
            display: "flex",
            alignItems: "center",
            justifyContent: "center",
            fontSize: pm(3),
          }}
        >
          {boxLabel}
        </div>
        <QrCode text={qrText} sizeCss={pm(14)} label={qrLabel} />
      </div>
    </div>
  );
}
