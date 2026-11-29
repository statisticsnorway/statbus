import { flagImage } from "@/lib/flag-emoji";
import { cn } from "@/lib/utils";

/**
 * A country's flag (p9xte6), drawn from its SVG (flagImage) at the height `className` gives, with
 * a thin edge so a white flag holds its shape on any background. Nothing without a code.
 */
export function CountryFlag({
  iso2,
  name,
  className,
}: {
  iso2: string | null | undefined;
  name: string | null | undefined;
  className?: string;
}) {
  const image = flagImage(iso2);
  if (!image) return null;
  return (
    // eslint-disable-next-line @next/next/no-img-element -- a small static SVG, no optimisation to gain
    <img
      src={image}
      alt={name ?? ""}
      title={name ?? undefined}
      className={cn("inline-block w-auto rounded-[2px] shadow-[0_0_0_1px_rgba(255,255,255,0.25)]", className)}
      data-installation-flag={iso2 ?? ""}
    />
  );
}
