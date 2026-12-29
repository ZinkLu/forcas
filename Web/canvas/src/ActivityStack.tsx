import * as Collapsible from "@radix-ui/react-collapsible";
import * as HoverCard from "@radix-ui/react-hover-card";
import { type FocusEvent, memo, type PointerEvent, type ReactNode, useEffect, useId, useRef, useState } from "react";
import s from "./ActivityStack.module.css";
import { isLinkedEntry, stepTime, type Timeline } from "./activity";
import { store } from "./bridge";
import { fold } from "./fold";
import { menu } from "./menus";
import { CardBody, Detail, Event, Events, Mark, StripBody, spoken } from "./Strip";
import type { Row } from "./types";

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
  const timeline = !!renderRow || strip.steps.some(isLinkedEntry);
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
      data-row={timeline ? undefined : ""}
      data-id={strip.id}
      data-kind="stack"
      open={open}
      onOpenChange={toggle}
    >
      <HoverCard.Root {...card.root}>
        <HoverCard.Trigger asChild {...card.trigger}>
          <Collapsible.Trigger
            {...(timeline && { "aria-controls": timelineId, "data-row": "" })}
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
      {timeline ? (
        // Keep notes and linked cards mounted in both layouts, including during a toggle.
        <div id={timelineId} className={s.timeline} data-open={open}>
          {strip.steps.map((x) => {
            if (!open && !isLinkedEntry(x)) return null;
            let content: ReactNode;
            if (x.row && renderRow) content = renderRow(x.row, open);
            else if (x.body?.type === "text") content = <Detail body={x.body} />;
            else return <Event key={x.id} x={x} ms={renderRow ? x.ms : stepTime(strip, x)} />;
            return (
              <div key={x.id} className={s.slot} data-row data-id={x.row?.id ?? x.id} data-kind={x.row?.kind ?? "text"}>
                {open && (
                  <span className={s.rail}>
                    <Mark x={x} />
                  </span>
                )}
                <div className="row">{content}</div>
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
          <Events strip={strip} all={all} />
        </Collapsible.Content>
      )}
    </Collapsible.Root>
  );
});
