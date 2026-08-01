import * as mo from 'movy';

// A teaching-scale reconstruction of an advanced-package exploded view.
mo.setBackgroundColor('#252525');
mo.setDefaultEase('power2.inOut');
mo.setDefaultDuration(1.1);
mo.usePerspectiveCamera();
mo.cameraMoveTo({ position: [7.5, 5.4, 8.2], lookAt: [0, 0, 0], duration: 0 });

const packageGroup = mo.addGroup({ ry: -0.32, rz: -0.15 });
const pcb = packageGroup.addGroup();
const abf = packageGroup.addGroup();
const interposer = packageGroup.addGroup();
const compute = packageGroup.addGroup();
const lid = packageGroup.addGroup();

const baseParts = [
  pcb.addCube({ sx: 5.2, sy: 0.2, sz: 3.8, color: '#14616b', lighting: true }),
  abf.addCube({ sx: 4.55, sy: 0.1, sz: 3.2, color: '#d1a442', lighting: true }),
  interposer.addCube({ sx: 3.75, sy: 0.13, sz: 2.6, color: '#92959b', lighting: true }),
  compute.addCube({ sx: 3.15, sy: 0.16, sz: 2.2, color: '#303338', lighting: true }),
  lid.addCube({ sx: 3.55, sy: 0.2, sz: 2.6, color: '#d8d8d5', lighting: true }),
];

// Two chiplets and four HBM stacks make the compute layer readable at a glance.
[-0.72, 0.72].forEach((x) => {
  compute.addCube({
    x,
    y: 0.16,
    sx: 1.15,
    sy: 0.24,
    sz: 1.45,
    color: '#111318',
    lighting: true,
  });
});

[-1.28, 1.28].forEach((x) => {
  [-0.58, 0.58].forEach((z) => {
    compute.addCube({
      x,
      y: 0.16,
      z,
      sx: 0.42,
      sy: 0.21,
      sz: 0.5,
      color: '#595d68',
      lighting: true,
    });
  });
});

// Copper routing stays attached to the PCB as it moves away from the package.
const tracePaths = [
  [[-2.0, 0.12, -1.25], [-0.9, 0.12, -1.25], [-0.3, 0.12, -0.7]],
  [[-1.7, 0.12, 0.95], [-0.35, 0.12, 0.95], [0.45, 0.12, 0.42]],
  [[0.65, 0.12, -1.22], [1.85, 0.12, -1.22], [2.05, 0.12, -0.58]],
  [[0.8, 0.12, 1.05], [1.62, 0.12, 1.05], [2.1, 0.12, 0.62]],
  [[-2.02, 0.12, 0.15], [-1.18, 0.12, 0.15], [-0.62, 0.12, 0.52]],
];

tracePaths.forEach((points, index) => {
  pcb.addPolyline(points, {
    color: '#edaa38',
    lineWidth: 0.035,
  }).wipeIn({ t: 3.2 + index * 0.1, duration: 0.45 });
});

// A small grid of gold bumps represents the dense vertical interconnects.
for (let x = -1.05; x <= 1.05; x += 0.35) {
  for (let z = -0.75; z <= 0.75; z += 0.3) {
    interposer.addCylinder({
      x,
      y: 0.16,
      z,
      sx: 0.055,
      sy: 0.16,
      sz: 0.055,
      color: '#f0c45b',
      lighting: true,
    }).grow({ t: 4.25, duration: 0.22 });
  }
}

// Through-silicon vias make the vertical path visible without overwhelming the scene.
[-1.2, -0.4, 0.4, 1.2].forEach((x) => {
  interposer.addCylinder({
    x,
    y: 0.13,
    z: -0.92,
    sx: 0.09,
    sy: 0.42,
    sz: 0.09,
    color: '#de8d28',
    lighting: true,
  }).grow({ t: 4.6, duration: 0.28 });
});

const explosion = [
  { group: pcb, y: -1.35 },
  { group: abf, y: -0.62 },
  { group: interposer, y: 0.15 },
  { group: compute, y: 1.05 },
  { group: lid, y: 2.0 },
];

baseParts.forEach((part, index) => part.fadeIn({ t: index * 0.1, duration: 0.42 }));
explosion.forEach(({ group, y }) => group.moveTo({ y, t: 0.95, duration: 1.35 }));

function label(text, y, color, t) {
  mo.addText(text, {
    x: -3.55,
    y,
    scale: 0.25,
    color,
    billboarding: true,
  }).fadeIn({ t, duration: 0.35 });
}

mo.addText('ADVANCED PACKAGING', {
  x: -3.55,
  y: -2.95,
  scale: 0.38,
  color: 'white',
  billboarding: true,
}).fadeIn({ t: 0.25, duration: 0.55 });

mo.addText('EXPLODED VIEW', {
  x: -3.55,
  y: -3.35,
  scale: 0.19,
  color: '#b5b5b5',
  billboarding: true,
}).reveal({ t: '<', duration: 0.5 });

label('HEAT SPREADER', 2.25, '#e3e3e0', 2.35);
label('CHIPLETS + HBM', 1.23, '#c9cad0', 2.55);
label('SILICON INTERPOSER', 0.3, '#b7b9be', 2.75);
label('ABF BUILD-UP FILM', -0.5, '#dfb75a', 2.95);
label('PCB SUBSTRATE', -1.3, '#58a6aa', 3.15);

mo.cameraMoveTo({
  position: [6.3, 4.1, 7.0],
  lookAt: [0, 0.25, 0],
  t: 1.55,
  duration: 2.7,
});

mo.cameraMoveTo({
  position: [3.7, 2.35, 4.5],
  lookAt: [0, 0.55, 0],
  t: 5.15,
  duration: 2.5,
});

mo.cameraMoveTo({
  position: [1.8, 2.0, 3.2],
  lookAt: [0, 0.8, 0],
  t: 8.1,
  duration: 2.2,
});
