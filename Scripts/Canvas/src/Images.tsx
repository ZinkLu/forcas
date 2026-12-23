import { memo } from "react";
import { post } from "./bridge";
import { Glyph } from "./glyph";
import type { ImageRef } from "./types";
import { useAsset } from "./ui";
import s from "./Images.module.css";

function Picture({ image }: { image: ImageRef }) {
  const { at, asset } = useAsset(image.key, "image"), name = image.alt || "Image";
  return (
    <button
      type="button" ref={e => { at.current = e; }} className={`${s.tile} chrome`} aria-label={name} title={name}
      disabled={!asset} onClick={() => post({ action: "openImage", key: image.key! })}
    >
      {asset
        ? <img src={asset.src} alt="" draggable={false} />
        : <><Glyph name="file-text" /><small>{asset === null ? "Unavailable" : name}</small></>}
    </button>
  );
}

// elyx: blocks/message-cards.elyx#imageReference
/** One picture is large, several are small. Their place is fixed, so a picture that arrives moves nothing. */
export const Images = memo(({ images }: { images: ImageRef[] }) => (
  <div className={s.images} data-one={images.length === 1 || undefined}>
    {images.map((x, i) => <Picture key={x.key ?? i} image={x} />)}
  </div>
));
