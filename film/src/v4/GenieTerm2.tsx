import React from "react";
import { AbsoluteFill, Audio, Img, Sequence, staticFile, useCurrentFrame } from "remotion";
import { Grain } from "../lib/backdrop";
import { EndCard } from "../lib/endcard";
import { MonoFamily, SansFamily, loadFonts } from "../lib/fonts";
import { Ease, Spring, mix, ramp, springAt } from "../kit/motion";
import { Studio, World, withDrift } from "../kit/stage";
import { T } from "../kit/tokens";

loadFonts();

export const GENIE2_FPS = 60;
export const GENIE2_DURATION = 1920; // 32.0s @ 60fps

const WIN_W = 1512;
const WIN_H = 949;

const FrameWindow: React.FC<{ children: React.ReactNode }> = ({ children }) => (
    <div
        style={{
            position: "relative",
            width: WIN_W,
            height: WIN_H,
            borderRadius: 14,
            overflow: "hidden",
            boxShadow: "0 44px 120px rgba(0,0,0,0.72), 0 0 0 1px rgba(255,255,255,0.12)",
            background: "#0b0c0f",
        }}
    >
        {children}
    </div>
);

const Caption: React.FC<{ title: string; detail?: string; start: number; end: number }> = ({ title, detail, start, end }) => {
    const f = useCurrentFrame();
    const enter = ramp(f, start, start + 26, Ease.enter);
    const exit = ramp(f, end - 26, end, Ease.glide);
    const a = enter * (1 - exit);
    if (a <= 0.002) return null;
    return (
        <>
            <div
                style={{
                    position: "absolute",
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 220,
                    opacity: a,
                    background: "linear-gradient(to top, rgba(7,7,8,0.92) 0%, rgba(7,7,8,0.56) 52%, rgba(7,7,8,0) 100%)",
                    pointerEvents: "none",
                }}
            />
            <div
                style={{
                    position: "absolute",
                    left: 88,
                    bottom: 44,
                    opacity: a,
                    transform: `translateY(${(1 - enter) * 14 - exit * 8}px)`,
                    pointerEvents: "none",
                }}
            >
                <div
                    style={{
                        fontFamily: SansFamily,
                        fontWeight: 600,
                        fontSize: 34,
                        letterSpacing: "-0.02em",
                        color: "rgba(244,246,250,0.98)",
                        textShadow: "0 4px 24px rgba(0,0,0,0.85)",
                    }}
                >
                    {title}
                </div>
                {detail ? (
                    <div
                        style={{
                            marginTop: 6,
                            fontFamily: MonoFamily,
                            fontSize: 18,
                            letterSpacing: "0.01em",
                            color: "rgba(196,204,220,0.9)",
                            textShadow: "0 2px 16px rgba(0,0,0,0.85)",
                        }}
                    >
                        {detail}
                    </div>
                ) : null}
            </div>
        </>
    );
};

// 0..240 (4.0s): Calm kinetic title reveal.
const TitleScene: React.FC = () => {
    const f = useCurrentFrame();
    const name = "GenieTerm 2";
    const typed = Math.max(0, Math.min(name.length, Math.floor((f - 22) / 4)));
    const subIn = ramp(f, 82, 126, Ease.enter);
    const metaIn = ramp(f, 114, 152, Ease.enter);
    const out = ramp(f, 198, 238, Ease.glide);
    const blink = f < 22 + name.length * 4 + 24 ? 1 : Math.floor(f / 26) % 2 === 0 ? 1 : 0.18;

    return (
        <AbsoluteFill style={{ opacity: 1 - out, filter: `blur(${out * 8}px)` }}>
            <Studio light={0.85}>
                <AbsoluteFill style={{ alignItems: "center", justifyContent: "center" }}>
                    <div style={{ display: "flex", flexDirection: "column", alignItems: "center" }}>
                        <div style={{ display: "flex", alignItems: "center" }}>
                            <span
                                style={{
                                    fontFamily: SansFamily,
                                    fontWeight: 600,
                                    fontSize: 96,
                                    letterSpacing: "-0.03em",
                                    lineHeight: 1,
                                    color: T.fg,
                                    whiteSpace: "pre",
                                }}
                            >
                                {name.slice(0, typed)}
                            </span>
                            <span
                                style={{
                                    display: "inline-block",
                                    marginLeft: 8,
                                    width: 30,
                                    height: 76,
                                    borderRadius: 4,
                                    background: "#3B9EFF",
                                    opacity: blink,
                                }}
                            />
                        </div>
                        <div
                            style={{
                                marginTop: 28,
                                fontFamily: SansFamily,
                                fontWeight: 450,
                                fontSize: 34,
                                letterSpacing: "-0.015em",
                                color: "rgba(225,230,240,0.82)",
                                opacity: subIn,
                                transform: `translateY(${(1 - subIn) * 14}px)`,
                            }}
                        >
                            Your terminal, across machines.
                        </div>
                        <div
                            style={{
                                marginTop: 18,
                                fontFamily: MonoFamily,
                                fontSize: 20,
                                color: "rgba(155,164,180,0.7)",
                                opacity: metaIn,
                                transform: `translateY(${(1 - metaIn) * 10}px)`,
                            }}
                        >
                            Rust · AppKit · Apple silicon
                        </div>
                    </div>
                </AbsoluteFill>
            </Studio>
        </AbsoluteFill>
    );
};

// 240..720 (8.0s): Real GenieTerm 2.0 native workspace — Dark → Light wipe → Left tabs.
const WorkspaceScene: React.FC = () => {
    const f = useCurrentFrame();
    const enter = springAt(f, 0, Spring.large);
    const out = ramp(f, 444, 480, Ease.glide);
    const wipe = ramp(f, 155, 235, Ease.move);
    const sidebarIn = ramp(f, 315, 345, Ease.enter);

    const cam = withDrift(
        {
            x: WIN_W * 0.5,
            y: WIN_H * 0.5 + (1 - enter) * 44,
            zoom: mix(0.86, 1.03, enter) + ramp(f, 0, 480, Ease.glide) * 0.04,
            rx: mix(9, 0, enter),
            ry: mix(-6, 0, enter) + ramp(f, 235, 360, Ease.glide) * 1.8,
        },
        f,
        0.7,
    );

    const cut = wipe * 125;

    return (
        <AbsoluteFill style={{ opacity: ramp(f, 0, 26, Ease.enter) * (1 - out) }}>
            <Studio light={1}>
                <World cam={cam}>
                    <FrameWindow>
                        <Img src={staticFile("native/workspace-dark.webp")} style={{ position: "absolute", inset: 0, width: WIN_W, height: WIN_H }} />
                        <div
                            style={{
                                position: "absolute",
                                inset: 0,
                                clipPath: `polygon(0 0, ${cut}% 0, ${Math.max(0, cut - 18)}% 100%, 0 100%)`,
                            }}
                        >
                            <Img src={staticFile("native/workspace-light.webp")} style={{ width: WIN_W, height: WIN_H }} />
                        </div>
                        <div style={{ position: "absolute", inset: 0, opacity: sidebarIn }}>
                            <Img src={staticFile("native/workspace-sidebar.webp")} style={{ width: WIN_W, height: WIN_H }} />
                        </div>
                    </FrameWindow>
                </World>
                <Caption title="Native speed, dark or light." detail="CoreText rendering · Rust terminal engine · Top or left tabs" start={18} end={455} />
            </Studio>
        </AbsoluteFill>
    );
};

// 720..1140 (7.0s): Remote machine inspection — GPU host monitor + Ports & Forward modal.
const RemoteScene: React.FC = () => {
    const f = useCurrentFrame();
    const enter = ramp(f, 0, 28, Ease.enter);
    const out = ramp(f, 386, 420, Ease.glide);
    const pan = ramp(f, 25, 195, Ease.move);
    const portsIn = ramp(f, 205, 240, Ease.enter);

    const cam = withDrift(
        {
            x: mix(WIN_W * 0.56, WIN_W * 0.68, pan) * (1 - portsIn) + WIN_W * 0.5 * portsIn,
            y: mix(WIN_H * 0.5, WIN_H * 0.44, pan) * (1 - portsIn) + WIN_H * 0.5 * portsIn,
            zoom: mix(1.06, 1.38, pan) * (1 - portsIn) + mix(1.02, 1.08, ramp(f, 215, 420, Ease.glide)) * portsIn,
            rx: mix(2, 0, enter),
            ry: mix(4, -2, pan) * (1 - portsIn),
        },
        f,
        0.55,
    );

    return (
        <AbsoluteFill style={{ opacity: enter * (1 - out) }}>
            <Studio light={0.95}>
                <World cam={cam}>
                    <FrameWindow>
                        <Img src={staticFile("native/workspace-dark.webp")} style={{ position: "absolute", inset: 0, width: WIN_W, height: WIN_H }} />
                        <div style={{ position: "absolute", inset: 0, opacity: portsIn }}>
                            <Img src={staticFile("native/ports-modal.webp")} style={{ width: WIN_W, height: WIN_H }} />
                        </div>
                    </FrameWindow>
                </World>
                <Caption title="See the whole remote machine." detail="Durable SSH · Live GPU telemetry · One-click port forwarding" start={16} end={396} />
            </Studio>
        </AbsoluteFill>
    );
};

// 1140..1530 (6.5s): Command AI bottom dock + native instant-apply Settings.
const ToolsScene: React.FC = () => {
    const f = useCurrentFrame();
    const enter = ramp(f, 0, 28, Ease.enter);
    const out = ramp(f, 356, 390, Ease.glide);
    const settingsIn = ramp(f, 195, 228, Ease.enter);

    const cam = withDrift(
        {
            x: mix(WIN_W * 0.48, WIN_W * 0.5, ramp(f, 0, 195, Ease.glide)),
            y: mix(WIN_H * 0.58, WIN_H * 0.64, ramp(f, 0, 195, Ease.glide)) * (1 - settingsIn) + WIN_H * 0.48 * settingsIn,
            zoom: mix(1.08, 1.24, ramp(f, 0, 195, Ease.glide)) * (1 - settingsIn) + mix(1.02, 1.09, ramp(f, 200, 390, Ease.glide)) * settingsIn,
            rx: mix(3, 0, enter),
            ry: mix(-3, 2, ramp(f, 0, 390, Ease.glide)),
        },
        f,
        0.5,
    );

    return (
        <AbsoluteFill style={{ opacity: enter * (1 - out) }}>
            <Studio light={0.9}>
                <World cam={cam}>
                    <FrameWindow>
                        <Img src={staticFile("native/command-ai.webp")} style={{ position: "absolute", inset: 0, width: WIN_W, height: WIN_H, objectFit: "cover", objectPosition: "top" }} />
                        <div style={{ position: "absolute", inset: 0, opacity: settingsIn }}>
                            <Img src={staticFile("native/settings.webp")} style={{ width: WIN_W, height: WIN_H, objectFit: "cover", objectPosition: "top" }} />
                        </div>
                    </FrameWindow>
                </World>
                <Caption
                    title={f < 210 ? "It suggests. You decide." : "Built for macOS, end to end."}
                    detail={f < 210 ? "Command AI · Compose, Fix & Explain with full context review" : "Instant-apply native Settings · Live themes, fonts & ligatures"}
                    start={16}
                    end={365}
                />
            </Studio>
        </AbsoluteFill>
    );
};

export const GenieTerm2: React.FC<{ audio?: string }> = ({ audio }) => {
    const f = useCurrentFrame();
    const vol = (frame: number) => {
        const fadeIn = Math.min(1, frame / 45);
        const fadeOut = Math.min(1, Math.max(0, (GENIE2_DURATION - frame) / 90));
        return 0.85 * fadeIn * fadeOut;
    };

    return (
        <AbsoluteFill style={{ background: "#070708" }}>
            {audio ? <Audio src={staticFile(audio)} volume={vol} /> : null}
            <Sequence from={0} durationInFrames={240} name="Title">
                <TitleScene />
            </Sequence>
            <Sequence from={240} durationInFrames={480} name="Workspace">
                <WorkspaceScene />
            </Sequence>
            <Sequence from={720} durationInFrames={420} name="Remote & Ports">
                <RemoteScene />
            </Sequence>
            <Sequence from={1140} durationInFrames={390} name="Command AI & Settings">
                <ToolsScene />
            </Sequence>
            <Sequence from={1530} durationInFrames={390} name="EndCard">
                <Studio light={0.6}>
                    <EndCard start={0} title="GenieTerm 2" tagline="Your terminal, across machines." subtitle="Apple silicon · macOS 13+ · Apache-2.0" />
                </Studio>
            </Sequence>
            <Grain opacity={f > 1520 ? 0.02 : 0.03} />
        </AbsoluteFill>
    );
};
