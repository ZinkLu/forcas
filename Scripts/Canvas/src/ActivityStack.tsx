import * as Collapsible from "@radix-ui/react-collapsible";
import * as HoverCard from "@radix-ui/react-hover-card";
import { memo, useEffect, useRef, useState, type FocusEvent, type PointerEvent } from "react";
import { store } from "./bridge";
import { fold } from "./fold";
import { menu } from "./menus";
import type { Strip } from "./steps";
import { CardBody, Events, spoken, StripBody } from "./Strip";
import s from "./ActivityStack.module.css";

/** One card per strip. Radix gives the timing, the portal and the edge flip; focus and clicks never open it. */
function useCard() {
  const [open, setOpen] = useState(false), [at, setAt] = useState<string>();
  const [side, setSide] = useState<"top" | "bottom">("top");
  const muted = useRef(false), dismiss = useRef(() => setOpen(false));
  const show = (next: boolean) => { setOpen(next); menu(next, dismiss.current); };
  useEffect(() => () => menu(false, dismiss.current), []);
  return {
    at, side,
    root: {
      open, openDelay: 300, closeDelay: 120,
      onOpenChange: (next: boolean) => show(next && !muted.current),
    },
    trigger: {
      onFocus: (e: FocusEvent) => e.preventDefault(),
      // The side is chosen once, so taller text never flips the card.
      onPointerEnter: (e: PointerEvent) =>
        setSide(e.currentTarget.getBoundingClientRect().top < 88 ? "bottom" : "top"),
      onPointerOver: (e: PointerEvent) =>
        setAt((e.target as Element).closest<HTMLElement>("[data-step]")?.dataset.step),
      onPointerDown: () => { muted.current = true; show(false); },
      onPointerLeave: () => { muted.current = false; },
    },
  };
}

// elyx: blocks/activity-stack.elyx#activityStack, #activityStackFailed
type Props = { strip: Strip; live?: boolean };
export const ActivityStack = memo(function ActivityStack({ strip, live }: Props) {
  const [open, setOpen] = useState(() => store.isOpen(strip.id)), [all, setAll] = useState(false);
  const base = useRef(live ? 0 : strip.steps.length), card = useCard();
  const toggle = (o: boolean) => { store.open(strip.id, o); fold(() => setOpen(o)); };
  return (
    <Collapsible.Root className={s.row} open={open} onOpenChange={toggle}>
      <HoverCard.Root {...card.root}>
        <HoverCard.Trigger asChild {...card.trigger}>
          <Collapsible.Trigger className={`${s.strip} chrome`} aria-label={spoken(strip)}>
            <StripBody strip={strip} base={base.current} />
          </Collapsible.Trigger>
        </HoverCard.Trigger>
        <HoverCard.Portal>
          <HoverCard.Content
            className={`${s.card} chrome`} side={card.side} align="start" sideOffset={4} avoidCollisions={false}
          >
            <CardBody strip={strip} at={card.at} />
          </HoverCard.Content>
        </HoverCard.Portal>
      </HoverCard.Root>
      <Collapsible.Content
        className={s.events} onAnimationEnd={e => { if (e.target === e.currentTarget) setAll(open); }}
      >
        <Events steps={strip.steps} ms={strip.ms} all={all} />
      </Collapsible.Content>
    </Collapsible.Root>
  );
});
