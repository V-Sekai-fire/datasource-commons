// SPDX-License-Identifier: Apache-2.0
// lotzoom.js: a .lot with Deep Zoom's controls. OpenSeadragon gives the pan and zoom (drag, pinch, double click,
// keyboard, zoom buttons; the mouse wheel scrolls the page) over blank tiles the size of the .lot; ThorVG (@thorvg/webcanvas, WebAssembly)
// draws the .lot itself over them at the screen's resolution, for the view on screen, so it stays vector at any zoom
// and keeps playing. Needs OpenSeadragon and ThorVG's webcanvas loaded first.
//
//   const zoom = await LotZoom.create(element, {lot, prefixUrl, wasm});
//   zoom.play(fromStart); zoom.pause(); zoom.end();  zoom.playing, zoom.ended
//   element.addEventListener('lotzoom-ended', ...)
(function () {
  let thorvg = null;
  const engine = (wasm) => thorvg || (thorvg = ThorVG.init({renderer: 'sw', locateFile: (file) => wasm + file}));
  const BLANK = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';

  async function create(element, options) {
    const [TVG, text] = await Promise.all([engine(options.wasm), fetch(options.lot).then((r) => r.text())]);
    const lot = JSON.parse(text);
    const last = lot.op - lot.ip - 1;
    // The mouse wheel scrolls the page, as anywhere else on it; it does not zoom.
    const viewer = OpenSeadragon({element, prefixUrl: options.prefixUrl, visibilityRatio: 0.5, maxZoomPixelRatio: 8,
      gestureSettingsMouse: {scrollToZoom: false},
      tileSources: {width: lot.w, height: lot.h, tileSize: 1024, minLevel: 0, getTileUrl: () => BLANK}});
    const overlay = document.createElement('canvas');
    overlay.setAttribute('aria-hidden', 'true');
    overlay.style.cssText = 'position:absolute;left:0;top:0;width:100%;height:100%;pointer-events:none';
    viewer.canvas.appendChild(overlay);
    const animation = new TVG.LottieAnimation();
    animation.load(text);
    const picture = animation.picture;
    picture.size(lot.w, lot.h);
    let canvas = null, frame = 0, start = 0, from = 0, queued = false;
    const zoom = {playing: false, ended: false};
    const draw = () => {
      queued = false;
      const item = viewer.world.getItemAt(0);
      if (!item) return;
      // The size comes from the viewer's box, never from the overlay: ThorVG's canvas sets the overlay's CSS size to
      // the pixel size it is given, which on a high-DPI screen would grow the overlay on every draw.
      const dpr = window.devicePixelRatio || 1;
      const width = Math.max(1, Math.round(element.clientWidth * dpr)), height = Math.max(1, Math.round(element.clientHeight * dpr));
      if (!canvas) {
        canvas = new TVG.Canvas(overlay, {width, height, enableDevicePixelRatio: false});
        canvas.add(picture);
      } else if (overlay.width !== width || overlay.height !== height) {
        canvas.resize(width, height);
      }
      overlay.style.width = '100%';
      overlay.style.height = '100%';
      const origin = item.imageToViewerElementCoordinates(new OpenSeadragon.Point(0, 0));
      const corner = item.imageToViewerElementCoordinates(new OpenSeadragon.Point(lot.w, 0));
      picture.scale((corner.x - origin.x) / lot.w * dpr);
      picture.translate(origin.x * dpr, origin.y * dpr);
      animation.frame(frame);
      canvas.update().render();
    };
    const redraw = () => { if (!queued) { queued = true; requestAnimationFrame(draw); } };
    viewer.addHandler('update-viewport', redraw);
    viewer.addHandler('resize', redraw);
    viewer.addOnceHandler('open', redraw);
    const tick = (now) => {
      if (!zoom.playing) return;
      frame = Math.min(last, from + (now - start) / 1000 * lot.fr);
      draw();
      if (frame >= last) {
        zoom.playing = false;
        zoom.ended = true;
        element.dispatchEvent(new Event('lotzoom-ended'));
      } else requestAnimationFrame(tick);
    };
    zoom.play = (fromStart) => {
      from = fromStart || zoom.ended ? 0 : frame;
      start = performance.now();
      zoom.playing = true;
      zoom.ended = false;
      requestAnimationFrame(tick);
    };
    zoom.pause = () => { zoom.playing = false; };
    zoom.end = () => { zoom.playing = false; zoom.ended = true; frame = last; redraw(); };
    return zoom;
  }

  window.LotZoom = {create};
})();
