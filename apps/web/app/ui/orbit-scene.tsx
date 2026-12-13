"use client";

import { useEffect, useMemo, useRef, useState } from "react";
import { useInView } from "motion/react";
import { Canvas, useFrame, useThree } from "@react-three/fiber";
import * as THREE from "three";

/**
 * The Orbit as a living field: particle rings on tilted ellipses around a soft core, anchored on the Orbit mark
 * (the element matched by `anchor`). Purely decorative and hidden from assistive technology. Without WebGL the
 * CSS orbital field behind it remains. Small screens and Reduce Motion skip this module.
 */
export default function OrbitScene({ anchor }: { anchor: string }) {
  const host = useRef<HTMLDivElement>(null);
  const inView = useInView(host);
  const [focus, setFocus] = useState<[number, number]>([0.3, 0.32]);
  const [ready] = useState(() => {
    const gl = document.createElement("canvas").getContext("webgl2");
    gl?.getExtension("WEBGL_lose_context")?.loseContext();
    return !!gl;
  });

  useEffect(() => {
    const element = host.current, mark = element?.parentElement?.querySelector(anchor);
    const place = () => {
      if (!element || !mark) return;
      const box = element.getBoundingClientRect(), at = mark.getBoundingClientRect();
      if (box.width && box.height) setFocus([(at.left + at.width / 2 - box.left) / box.width, (at.top + at.height / 2 - box.top) / box.height]);
    };
    place();
    const observer = new ResizeObserver(place);
    if (element) observer.observe(element);
    return () => observer.disconnect();
  }, [anchor]);

  return <div ref={host} className="orbit-scene" aria-hidden="true">
    {ready && <Canvas camera={{ position: [0, 0, 10], fov: 45 }} dpr={[1, 1.25]} frameloop="demand"
      gl={{ antialias: false, alpha: true, powerPreference: "low-power" }}>
      <Field focus={focus} inView={inView} />
    </Canvas>}
  </div>;
}

/** A round, soft point sprite drawn once on a canvas. */
function dot(inner: string, outer: string, size = 64) {
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = size;
  const context = canvas.getContext("2d")!;
  const gradient = context.createRadialGradient(size / 2, size / 2, 0, size / 2, size / 2, size / 2);
  gradient.addColorStop(0, inner);
  gradient.addColorStop(0.35, outer);
  gradient.addColorStop(1, "rgba(0,0,0,0)");
  context.fillStyle = gradient;
  context.fillRect(0, 0, size, size);
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  return texture;
}

type Ring = { count: number; rx: number; ry: number; spread: number; tilt: [number, number, number]; speed: number; palette: string[]; size: number };

const rings: Ring[] = [
  { count: 1400, rx: 2.1, ry: 0.72, spread: 0.1, tilt: [1.02, 0.2, -0.34], speed: 0.12, palette: ["#e6ffa8", "#c7ef59", "#f7f1df"], size: 0.11 },
  { count: 2200, rx: 3.8, ry: 1.3, spread: 0.24, tilt: [1.14, -0.12, -0.24], speed: 0.065, palette: ["#5fd3a0", "#a1edbb", "#d2f48b"], size: 0.095 },
  { count: 2800, rx: 6.4, ry: 2.25, spread: 0.46, tilt: [1.22, 0.05, -0.16], speed: 0.034, palette: ["#f7f1df", "#e0b07a", "#5fd3a0"], size: 0.085 },
  { count: 3200, rx: 10.5, ry: 3.8, spread: 1.4, tilt: [1.3, -0.04, -0.1], speed: 0.016, palette: ["#a1edbb", "#f7f1df", "#8fb8ff"], size: 0.07 },
];

function ringGeometry({ count, rx, ry, spread, palette }: Ring) {
  const positions = new Float32Array(count * 3), colors = new Float32Array(count * 3), color = new THREE.Color();
  for (let i = 0; i < count; i++) {
    const angle = Math.random() * Math.PI * 2, drift = (Math.random() - 0.5) * spread * (0.4 + Math.random());
    positions.set([Math.cos(angle) * (rx + drift), Math.sin(angle) * (ry + drift * 0.6), (Math.random() - 0.5) * spread * 0.7], i * 3);
    color.set(palette[i % palette.length]).multiplyScalar(0.55 + Math.random() * 0.6);
    colors.set([color.r, color.g, color.b], i * 3);
  }
  const geometry = new THREE.BufferGeometry();
  geometry.setAttribute("position", new THREE.BufferAttribute(positions, 3));
  geometry.setAttribute("color", new THREE.BufferAttribute(colors, 3));
  return geometry;
}

function starGeometry() {
  const positions = new Float32Array(500 * 3);
  for (let i = 0; i < 500; i++) positions.set([(Math.random() - 0.5) * 30, (Math.random() - 0.5) * 20, -4 - Math.random() * 8], i * 3);
  const geometry = new THREE.BufferGeometry();
  geometry.setAttribute("position", new THREE.BufferAttribute(positions, 3));
  return geometry;
}

function Field({ focus, inView }: { focus: [number, number]; inView: boolean }) {
  const { viewport, pointer, invalidate } = useThree();
  // A short entrance, then only pointer activity wakes the field.
  useEffect(() => {
    if (!inView) return;
    let remaining = 60;
    let timer = 0;
    const frame = () => {
      timer = 0;
      if (document.hidden || remaining-- <= 0) return;
      invalidate();
      timer = window.setTimeout(frame, 1000 / 24);
    };
    const wake = () => {
      remaining = Math.max(remaining, 12);
      if (!timer) frame();
    };
    const visibility = () => {
      if (document.hidden) { clearTimeout(timer); timer = 0; }
      else if (remaining > 0) frame();
    };
    frame();
    document.addEventListener("visibilitychange", visibility);
    window.addEventListener("pointermove", wake, { passive: true });
    return () => { clearTimeout(timer); document.removeEventListener("visibilitychange", visibility); window.removeEventListener("pointermove", wake); };
  }, [invalidate,inView]);
  const rig = useRef<THREE.Group>(null);
  const spinners = useRef<(THREE.Group | null)[]>([]);
  const core = useRef<THREE.Sprite>(null);
  const sprite = useMemo(() => dot("rgba(255,255,255,1)", "rgba(255,255,255,.55)"), []);
  const glow = useMemo(() => dot("rgba(236,255,190,.95)", "rgba(199,239,89,.22)", 128), []);
  const geometries = useMemo(() => rings.map(ringGeometry), []);
  const stars = useMemo(() => starGeometry(), []);
  const x = (focus[0] - 0.5) * viewport.width, y = (0.5 - focus[1]) * viewport.height;

  useEffect(() => () => { geometries.forEach((g) => g.dispose()); stars.dispose(); sprite.dispose(); glow.dispose(); }, [geometries, stars, sprite, glow]);

  useFrame((state, delta) => {
    delta = Math.min(delta, 0.06);
    spinners.current.forEach((group, i) => { if (group) group.rotation.z += delta * rings[i].speed; });
    if (rig.current) {
      rig.current.rotation.y += (pointer.x * 0.12 - rig.current.rotation.y) * 0.14;
      rig.current.rotation.x += (-pointer.y * 0.08 - rig.current.rotation.x) * 0.14;
    }
    if (core.current) core.current.scale.setScalar(3.6 + Math.sin(state.clock.elapsedTime * 0.7) * 0.08);
  });

  return <>
    <points geometry={stars}>
      <pointsMaterial map={sprite} size={0.05} sizeAttenuation transparent opacity={0.55} depthWrite={false} blending={THREE.AdditiveBlending} color="#dfe8ff" />
    </points>
    <group ref={rig} position={[x, y, 0]}>
      <sprite ref={core} scale={3.6}>
        <spriteMaterial map={glow} transparent depthWrite={false} blending={THREE.AdditiveBlending} opacity={0.95} />
      </sprite>
      <sprite scale={9}>
        <spriteMaterial map={glow} transparent depthWrite={false} blending={THREE.AdditiveBlending} opacity={0.22} />
      </sprite>
      {rings.map((ring, i) => <group key={i} rotation={ring.tilt}>
        <group ref={(group) => { spinners.current[i] = group; }}>
          <points geometry={geometries[i]}>
            <pointsMaterial map={sprite} size={ring.size} sizeAttenuation vertexColors transparent opacity={1} depthWrite={false} blending={THREE.AdditiveBlending} />
          </points>
        </group>
        <lineLoop>
          <bufferGeometry onUpdate={(geometry) => geometry.setFromPoints(new THREE.EllipseCurve(0, 0, ring.rx, ring.ry).getPoints(160).map((p) => new THREE.Vector3(p.x, p.y, 0)))} />
          <lineBasicMaterial color="#d6eec4" transparent opacity={0.2} />
        </lineLoop>
      </group>)}
    </group>
  </>;
}
