import * as Collapsible from "@radix-ui/react-collapsible";
import * as HoverCard from "@radix-ui/react-hover-card";
import { memo, useEffect, useId, useRef, useState, type ReactNode, type FocusEvent, type PointerEvent } from "react";
import { store } from "./bridge";
import { fold } from "./fold";
import { menu } from "./menus";
import type { Timeline } from "./activity";
import type { Row } from "./types";
import { CardBody, Event, Events, Mark, spoken, StripBody } from "./Strip";
import s from "./ActivityStack.module.css";

/** One card per strip. Radix gives the timing, the portal and the edge flip; focus and clicks never open it. */
function useCard() {
  const [open, setOpen] = useState(false),
    [at, setAt] = useState<string>();
  const [side, setSide] = useState<"top" | "bottom">("top");
  const muted = useRef(false),
    dismiss = useRef(() => setOpen(false));
  const show = (next: boolean) => {
    setOpen(next);
    menu(next, dismiss.current);
  };
  useEffect(() => () => menu(false, dismiss.current), []);
  return {
    at,
    side,
    root: {
      open,
      openDelay: 300,
      closeDelay: 120,
      onOpenChange: (next: boolean) => show(next && !muted.current),
    },
    trigger: {
      onFocus: (e: FocusEvent) => e.preventDefault(),
      // The side is chosen once, so taller text never flips the card.
      onPointerEnter: (e: PointerEvent) => setSide(e.currentTarget.getBoundingClientRect().top < 88 ? "bottom" : "top"),
      onPointerOver: (e: PointerEvent) =>
        setAt((e.target as Element).closest<HTMLElement>("[data-step]")?.dataset.step),
      onPointerDown: () => {
        muted.current = true;
        show(false);
      },
      onPointerLeave: () => {
        muted.current = false;
      },
    },
  };
}

// elyx: blocks/activity-stack.elyx#activityStack, #activityStackFailed
type Props = { strip: Timeline; live?: boolean; renderRow?: (row: Row, rail: boolean) => ReactNode };
export const ActivityStack = memo(function ActivityStack({ strip, live, renderRow }: Props) {
  const [open, setOpen] = useState(() => store.isOpen(strip.id)),
    [all, setAll] = useState(false);
  const timelineId = useId();
  const base = useRef(live ? 0 : strip.steps.length),
    card = useCard();
  const toggle = (o: boolean) => {
    store.open(strip.id, o);
    fold(() => setOpen(o));
  };
  return (
    <Collapsible.Root
      className={s.row}
      data-row={renderRow ? undefined : ""}
      data-id={strip.id}
      data-kind="stack"
      open={open}
      onOpenChange={toggle}
    >
      <HoverCard.Root {...card.root}>
        <HoverCard.Trigger asChild {...card.trigger}>
          <Collapsible.Trigger
            {...(renderRow && { "aria-controls": timelineId, "data-row": "" })}
            className={`${s.strip} chrome`}
            aria-label={spoken(strip)}
          >
            <StripBody strip={strip} base={base.current} />
          </Collapsible.Trigger>
        </HoverCard.Trigger>
        <HoverCard.Portal>
          <HoverCard.Content
            className={`${s.card} chrome`}
            side={card.side}
            align="start"
            sideOffset={4}
            avoidCollisions={false}
          >
            <CardBody strip={strip} at={card.at} />
          </HoverCard.Content>
        </HoverCard.Portal>
      </HoverCard.Root>
      {renderRow ? (
        // The same keyed card stays mounted across both layouts, preserving form drafts and previews.
        <div id={timelineId} className={s.timeline} data-open={open}>
          {strip.steps.map((x) => {
            if (!x.row) return open && <Event key={x.id} x={x} ms={x.ms} />;
            if (x.folded && !open) return null;
            return (
              <div key={x.id} className={s.slot} data-row data-id={x.row.id} data-kind={x.row.kind}>
                {open && (
                  <span className={s.rail}>
                    <Mark x={x} />
                  </span>
                )}
                <div className="row">{renderRow(x.row, open)}</div>
              </div>
            );
          })}
        </div>
      ) : (
        <Collapsible.Content
          className={s.events}
          onAnimationEnd={(e) => {
            if (e.target === e.currentTarget) setAll(open);
          }}
        >
          <Events steps={strip.steps} ms={strip.ms} all={all} />
        </Collapsible.Content>
      )}
    </Collapsible.Root>
  );
});
