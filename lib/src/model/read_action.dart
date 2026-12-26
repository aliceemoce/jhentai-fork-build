enum ReadAction {
  toNext,
  toPrev,
  toLeft,
  toRight,
  back,
  toggleMenu,
  toggleFirstPageAlone,
  toggleFullScreen,

  /// NeeView `NextScrollPage` (Space / WheelDown): scroll down 0.9 viewport
  /// (user NeeView ScrollPage parameter Scroll=0.9), fall back to next page
  /// when already at the bottom.
  scrollDown,

  /// NeeView `PrevScrollPage` (Shift+Space / WheelUp): scroll up 0.9 viewport,
  /// fall back to previous page when already at the top.
  scrollUp,

  /// NeeView `NextValidBook`: open the next readable gallery in the download
  /// list order, skipping missing/empty galleries.
  nextBook,

  /// NeeView `PrevValidBook`: open the previous readable gallery in the download
  /// list order, skipping missing/empty galleries.
  prevBook,

  /// NeeView `FirstPage`.
  toFirstPage,

  /// NeeView `LastPage`.
  toLastPage,
}