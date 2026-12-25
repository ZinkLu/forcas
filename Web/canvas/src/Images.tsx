import { memo, type ReactNode } from "react";
import { post } from "./bridge";
import { Glyph } from "./glyph";
import s from "./Images.module.css";
import type { ImageRef } from "./types";
import { useAsset } from "./ui";

function Picture({ image }: { image: ImageRef }) {
  const { at, asset } = useAsset(image.key, "image"),
    name = image.alt || "Image";
  return (
    <button
      type="button"
      ref={(e) => {
        at.current = e;
      }}
      className={`${s.tile} chrome`}
      aria-label={name}
      title={name}
      disabled={!asset}
      onClick={() => post({ action: "openImage", key: image.key! })}
    >
      {asset ? (
        <img src={asset.src} alt="" draggable={false} />
      ) : (
        <>
          <Glyph name="file-text" />
          <small>{asset === null ? "Unavailable" : name}</small>
        </>
      )}
    </button>
  );
}

/** A picture that a text names by its path. `children` stand for it until it is there, and when it can't be shown. */
export function NamedImage({ path, alt, children }: { path: string; alt?: string; children: ReactNode }) {
  const key = `named:${path}`,
    { at, asset } = useAsset(key, "image", path);
  if (!asset)
    return (
      <span
        ref={(e) => {
          at.current = e;
        }}
      >
        {children}
      </span>
    );
  return (
    <button
      type="button"
      className={`${s.named} chrome`}
      aria-label={alt || "Image"}
      title={alt || undefined}
      onClick={() => post({ action: "openImage", key })}
    >
      <img src={asset.src} alt="" draggable={false} />
    </button>
  );
}

// elyx: blocks/message-cards.elyx#imageReference
/** One picture is large, several are small. Their place is fixed, so a picture that arrives moves nothing. */
export const Images = memo(({ images }: { images: ImageRef[] }) => (
  <div className={s.images} data-one={images.length === 1 || undefined}>
    {images.map((x, i) => (
      <Picture key={x.key ?? i} image={x} />
    ))}
  </div>
));
