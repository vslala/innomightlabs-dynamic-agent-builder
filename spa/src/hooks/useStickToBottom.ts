import { useCallback, useRef, useState } from "react";

/** How close to the bottom, in pixels, still counts as reading the latest message. */
const PINNED_THRESHOLD_PX = 80;
/** Closer than this is the bottom itself, whichever way the reader got there. */
const AT_END_PX = 2;

/**
 * Whether the transcript should keep following new content after a scroll. Any scroll up releases it, however small,
 * so a reader is never pulled back mid-sentence; scrolling down picks it up again near the bottom.
 */
export function followsAfterScroll(follows: boolean, movedUp: boolean, fromBottom: number): boolean {
  if (fromBottom <= AT_END_PX) return true;
  if (movedUp) return false;
  return follows || fromBottom <= PINNED_THRESHOLD_PX;
}

/**
 * Keeps a scrolling transcript on its newest content while the reader is at the bottom, and leaves it alone once they
 * scroll up to read. A ResizeObserver on the content follows everything that makes it taller (streamed text, images
 * loading, cards opening) with one instant jump per change, instead of a smooth scroll per streamed chunk.
 *
 * Attach `scrollRef` to the scrolling element, `contentRef` to the element inside it that grows, and call `onScroll`
 * from the scrolling element's scroll handler.
 */
export function useStickToBottom<TScroll extends HTMLElement = HTMLDivElement>() {
  const scrollElement = useRef<TScroll | null>(null);
  const pinned = useRef(true);
  const lastScrollTop = useRef(0);
  const [atBottom, setAtBottom] = useState(true);

  const scrollRef = useCallback((node: TScroll | null) => {
    scrollElement.current = node;
  }, []);

  const contentRef = useCallback((node: HTMLElement | null) => {
    if (!node) return;
    const observer = new ResizeObserver(() => {
      const scroller = scrollElement.current;
      if (scroller && pinned.current) scroller.scrollTop = scroller.scrollHeight;
    });
    observer.observe(node);
    // The scroller shrinks as the composer grows or a phone keyboard opens: the latest message must stay in view
    if (node.parentElement) observer.observe(node.parentElement);
    return () => observer.disconnect();
  }, []);

  const onScroll = useCallback(() => {
    const scroller = scrollElement.current;
    if (!scroller) return;
    const { scrollTop, scrollHeight, clientHeight } = scroller;
    const movedUp = scrollTop < lastScrollTop.current;
    lastScrollTop.current = scrollTop;
    pinned.current = followsAfterScroll(pinned.current, movedUp, scrollHeight - scrollTop - clientHeight);
    setAtBottom(pinned.current);
  }, []);

  /** Go to the newest content and follow it again, as after sending a message. */
  const scrollToBottom = useCallback((behavior: ScrollBehavior = "auto") => {
    const scroller = scrollElement.current;
    pinned.current = true;
    setAtBottom(true);
    scroller?.scrollTo({ top: scroller.scrollHeight, behavior });
  }, []);

  return { scrollRef, scrollElement, contentRef, onScroll, atBottom, scrollToBottom };
}
