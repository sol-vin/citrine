(function() {
  function initCubeApp() {
    try {
      const container = document.getElementById('header-cube-app');
      if (!container || container.dataset.initialized) return;
      container.dataset.initialized = 'true';

      const svgNS = 'http://www.w3.org/2000/svg';
      const svg = document.createElementNS(svgNS, 'svg');
      svg.setAttribute('class', 'cube-svg');
      svg.setAttribute('width', '64');
      svg.setAttribute('height', '64');
      svg.setAttribute('viewBox', '0 0 64 64');

      // 3D Cube Vertices centered at origin
      const s = 14;
      const baseVertices = [
        [-s, -s, -s],
        [ s, -s, -s],
        [ s,  s, -s],
        [-s,  s, -s],
        [-s, -s,  s],
        [ s, -s,  s],
        [ s,  s,  s],
        [-s,  s,  s]
      ];

      const edges = [
        [0,1], [1,2], [2,3], [3,0],
        [4,5], [5,6], [6,7], [7,4],
        [0,4], [1,5], [2,6], [3,7]
      ];

      const lineElems = edges.map(() => {
        const line = document.createElementNS(svgNS, 'line');
        line.setAttribute('class', 'cube-edge');
        svg.appendChild(line);
        return line;
      });

      container.appendChild(svg);

      // Target 45, 45, 45 degree rotation matrix
      const rad45 = Math.PI / 4;
      function matMult3x3(A, B) {
        const C = [[0, 0, 0], [0, 0, 0], [0, 0, 0]];
        for (let i = 0; i < 3; i++) {
          for (let j = 0; j < 3; j++) {
            C[i][j] = A[i][0] * B[0][j] + A[i][1] * B[1][j] + A[i][2] * B[2][j];
          }
        }
        return C;
      }

      const Rx45 = [
        [1, 0, 0],
        [0, Math.cos(rad45), -Math.sin(rad45)],
        [0, Math.sin(rad45), Math.cos(rad45)]
      ];
      const Ry45 = [
        [Math.cos(rad45), 0, Math.sin(rad45)],
        [0, 1, 0],
        [-Math.sin(rad45), 0, Math.cos(rad45)]
      ];
      const Rz45 = [
        [Math.cos(rad45), -Math.sin(rad45), 0],
        [Math.sin(rad45), Math.cos(rad45), 0],
        [0, 0, 1]
      ];
      const targetR = matMult3x3(Rz45, matMult3x3(Ry45, Rx45));

      // Initial orientation set directly to the 45 degree target position
      let R = targetR;

      const MIN_SPEED = 0.008;
      const MAX_SPEED = 0.18;
      const FRICTION = 0.985;
      const HOLD_DURATION = 5000; // 5 seconds still hold time
      const RAMP_DURATION = 1500; // 1.5 seconds smooth drift ramp up

      function getRandomDirection() {
        let rx = (Math.random() - 0.5) * 2;
        let ry = (Math.random() - 0.5) * 2;
        let rz = (Math.random() - 0.5) * 2;
        if (Math.abs(rx) < 0.2) rx += (rx >= 0 ? 0.4 : -0.4);
        if (Math.abs(ry) < 0.2) ry += (ry >= 0 ? 0.4 : -0.4);
        const len = Math.hypot(rx, ry, rz) || 1;
        return [rx / len, ry / len, rz / len];
      }

      let vx = 0;
      let vy = 0;
      let vz = 0;

      // Interaction & Animation States
      let prevMousePos = null;
      let centeringTimer = null;
      let isCentering = false;
      let isDriftRamping = false;
      let driftRampStartTime = 0;
      let startDriftVel = [0, 0, 0];
      let targetDriftVel = [0, 0, 0];

      function startDrifting() {
        const dir = getRandomDirection();
        const targetSpeed = MIN_SPEED * 1.5;
        targetDriftVel = [
          dir[0] * targetSpeed,
          dir[1] * targetSpeed,
          dir[2] * targetSpeed
        ];
        startDriftVel = [vx, vy, vz];
        isDriftRamping = true;
        driftRampStartTime = performance.now();
      }

      function triggerCenter() {
        if (centeringTimer) clearTimeout(centeringTimer);
        isCentering = true;
        isDriftRamping = false;
        vx = 0;
        vy = 0;
        vz = 0;
        centeringTimer = setTimeout(() => {
          isCentering = false;
          centeringTimer = null;
          startDrifting();
        }, HOLD_DURATION);
      }

      function triggerFastSpin() {
        if (centeringTimer) {
          clearTimeout(centeringTimer);
          centeringTimer = null;
        }
        isCentering = false;
        isDriftRamping = false;
        const dir = getRandomDirection();
        vx = dir[0] * MAX_SPEED;
        vy = dir[1] * MAX_SPEED;
        vz = dir[2] * MAX_SPEED;
      }

      container.style.cursor = 'pointer';

      // Start initial state held still at 45 degree angle for 5 seconds
      triggerCenter();

      container.addEventListener('click', (e) => {
        if (e.button === 0) {
          triggerFastSpin();
        }
      });

      container.addEventListener('contextmenu', (e) => {
        e.preventDefault();
        triggerCenter();
      });

      container.addEventListener('mouseenter', (e) => {
        prevMousePos = { x: e.clientX, y: e.clientY };
      });

      container.addEventListener('mouseleave', () => {
        prevMousePos = null;
      });

      container.addEventListener('mousemove', (e) => {
        if (isCentering) return;
        if (!prevMousePos) {
          prevMousePos = { x: e.clientX, y: e.clientY };
          return;
        }
        const dx = e.clientX - prevMousePos.x;
        const dy = e.clientY - prevMousePos.y;
        prevMousePos = { x: e.clientX, y: e.clientY };

        const deltaDist = Math.hypot(dx, dy);
        if (deltaDist > 0) {
          if (isDriftRamping) {
            isDriftRamping = false;
          }
          vy += dx * 0.0025;
          vx -= dy * 0.0025;
          vz += (dx - dy) * 0.001;

          const currentSpeed = Math.hypot(vx, vy, vz);
          if (currentSpeed > MAX_SPEED) {
            const scale = MAX_SPEED / currentSpeed;
            vx *= scale;
            vy *= scale;
            vz *= scale;
          }
        }
      });

      function transpose3x3(M) {
        return [
          [M[0][0], M[1][0], M[2][0]],
          [M[0][1], M[1][1], M[2][1]],
          [M[0][2], M[1][2], M[2][2]]
        ];
      }

      function animate() {
        if (isCentering) {
          const R_T = transpose3x3(R);
          const R_rel = matMult3x3(targetR, R_T);
          const trace = R_rel[0][0] + R_rel[1][1] + R_rel[2][2];
          const cosTheta = Math.min(1, Math.max(-1, (trace - 1) / 2));
          const theta = Math.acos(cosTheta);

          if (theta < 0.001) {
            R = targetR;
            vx = 0;
            vy = 0;
            vz = 0;
          } else {
            let rx = R_rel[2][1] - R_rel[1][2];
            let ry = R_rel[0][2] - R_rel[2][0];
            let rz = R_rel[1][0] - R_rel[0][1];
            let len = Math.hypot(rx, ry, rz);
            if (len < 1e-6) {
              rx = 1; ry = 0; rz = 0; len = 1;
            }
            const w = Math.min(0.2, Math.max(0.01, theta * 0.15));
            vx = (rx / len) * w;
            vy = (ry / len) * w;
            vz = (rz / len) * w;
          }
        } else if (isDriftRamping) {
          const elapsed = performance.now() - driftRampStartTime;
          const t = Math.min(1, elapsed / RAMP_DURATION);
          // Smoothstep interpolation t * t * (3 - 2 * t)
          const easeT = t * t * (3 - 2 * t);
          vx = startDriftVel[0] + (targetDriftVel[0] - startDriftVel[0]) * easeT;
          vy = startDriftVel[1] + (targetDriftVel[1] - startDriftVel[1]) * easeT;
          vz = startDriftVel[2] + (targetDriftVel[2] - startDriftVel[2]) * easeT;
          if (t >= 1) {
            isDriftRamping = false;
          }
        } else {
          vx *= FRICTION;
          vy *= FRICTION;
          vz *= FRICTION;

          let speed = Math.hypot(vx, vy, vz);

          if (speed < MIN_SPEED) {
            if (speed < 0.0001) {
              const dir = getRandomDirection();
              vx = dir[0] * MIN_SPEED;
              vy = dir[1] * MIN_SPEED;
              vz = dir[2] * MIN_SPEED;
            } else {
              const scale = MIN_SPEED / speed;
              vx *= scale;
              vy *= scale;
              vz *= scale;
            }
            speed = MIN_SPEED;
          } else if (speed > MAX_SPEED) {
            const scale = MAX_SPEED / speed;
            vx *= scale;
            vy *= scale;
            vz *= scale;
            speed = MAX_SPEED;
          }
        }

        const speed = Math.hypot(vx, vy, vz);
        if (speed > 0.00001) {
          const ax = vx / speed, ay = vy / speed, az = vz / speed;
          const cos = Math.cos(speed), sin = Math.sin(speed), c1 = 1 - cos;

          const dR = [
            [cos + ax*ax*c1,      ax*ay*c1 - az*sin, ax*az*c1 + ay*sin],
            [ay*ax*c1 + az*sin, cos + ay*ay*c1,      ay*az*c1 - ax*sin],
            [az*ax*c1 - ay*sin, az*ay*c1 + ax*sin, cos + az*az*c1]
          ];

          const nextR = [
            [0, 0, 0],
            [0, 0, 0],
            [0, 0, 0]
          ];
          for (let i = 0; i < 3; i++) {
            for (let j = 0; j < 3; j++) {
              nextR[i][j] = dR[i][0] * R[0][j] + dR[i][1] * R[1][j] + dR[i][2] * R[2][j];
            }
          }
          R = nextR;
        }

        const proj = baseVertices.map(v => [
          32 + (R[0][0]*v[0] + R[0][1]*v[1] + R[0][2]*v[2]),
          32 + (R[1][0]*v[0] + R[1][1]*v[1] + R[1][2]*v[2])
        ]);

        edges.forEach((edge, idx) => {
          const p1 = proj[edge[0]];
          const p2 = proj[edge[1]];
          lineElems[idx].setAttribute('x1', p1[0].toFixed(2));
          lineElems[idx].setAttribute('y1', p1[1].toFixed(2));
          lineElems[idx].setAttribute('x2', p2[0].toFixed(2));
          lineElems[idx].setAttribute('y2', p2[1].toFixed(2));
        });

        requestAnimationFrame(animate);
      }

      requestAnimationFrame(animate);
    } catch(err) {
      console.error("Cube init error:", err);
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', initCubeApp);
  }
  initCubeApp();
  setTimeout(initCubeApp, 100);
  setTimeout(initCubeApp, 500);
})();
