import React from "react";
import { Composition } from "remotion";
import { GENIE2_DURATION, GENIE2_FPS, GenieTerm2 } from "./v4/GenieTerm2";

export const Root: React.FC = () => (
    <Composition id="GenieTerm2" component={GenieTerm2} durationInFrames={GENIE2_DURATION} fps={GENIE2_FPS} width={1920} height={1080} />
);
