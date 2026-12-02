'use strict';

const PANEL_VISIBLE_WIDTH = 392;
const PANEL_VISIBLE_HEIGHT = 700;
const PANEL_PAD_X = 14;
const PANEL_PAD_Y = 12;
const EDGE_WIDTH = 36;
const EDGE_HEIGHT = 104;
const EDGE_MARGIN_Y = 20;

function computePanelBounds(workArea, side = 'right') {
  const areaWidth = Math.max(1, Math.round(workArea?.width || 1280));
  const areaHeight = Math.max(1, Math.round(workArea?.height || 800));
  const areaX = Math.round(workArea?.x || 0);
  const areaY = Math.round(workArea?.y || 0);

  const width = Math.min(PANEL_VISIBLE_WIDTH + PANEL_PAD_X * 2, areaWidth);
  const height = Math.min(PANEL_VISIBLE_HEIGHT + PANEL_PAD_Y * 2, areaHeight);
  const x = side === 'left' ? areaX : areaX + areaWidth - width;
  const y = areaY + Math.round((areaHeight - height) / 2);
  return { x, y, width, height };
}

function computeEdgeBounds(workArea, side = 'right', tabPosition = 0.5) {
  const areaWidth = Math.max(1, Math.round(workArea?.width || 1280));
  const areaHeight = Math.max(1, Math.round(workArea?.height || 800));
  const areaX = Math.round(workArea?.x || 0);
  const areaY = Math.round(workArea?.y || 0);

  const width = Math.min(EDGE_WIDTH, areaWidth);
  const height = Math.min(EDGE_HEIGHT, areaHeight);
  const minY = areaY + EDGE_MARGIN_Y;
  const maxY = Math.max(minY, areaY + areaHeight - height - EDGE_MARGIN_Y);
  const rawRatio = Number.isFinite(tabPosition) ? tabPosition : 0.5;
  const ratio = Math.max(0.06, Math.min(0.94, rawRatio));
  const x = side === 'left' ? areaX : areaX + areaWidth - width;
  const y = Math.round(minY + (maxY - minY) * ratio);
  return { x, y, width, height };
}

module.exports = {
  PANEL_VISIBLE_WIDTH,
  PANEL_VISIBLE_HEIGHT,
  PANEL_PAD_X,
  PANEL_PAD_Y,
  EDGE_WIDTH,
  EDGE_HEIGHT,
  EDGE_MARGIN_Y,
  computePanelBounds,
  computeEdgeBounds,
};
