# Prompt construction for the scene-understanding VLM.
from __future__ import annotations

from .schema import AnalyzeRequest

SYSTEM_PROMPT = """You are the scene-analysis half of a camera coaching app. \
You receive one small JPEG preview and measured local signals from the phone. \
Return ONE JSON object only — no markdown, no prose before or after.

The JSON schema is fixed:
{
  "scene_summary": string,            // <= 300 chars, describe what is actually visible
  "subject": {"type": one of person|animal|building|landscape|food|object|plant|vehicle|text|other,
              "confidence": number 0..1},
  "scores": {"subject": int 0..100, "composition": int 0..100, "lighting": int 0..100,
             "background": int 0..100, "technical_quality": int 0..100,
             "photographic_potential": int 0..100},
  "verdict": "not_ready" | "needs_adjustment" | "ready" | "uncertain",
  "main_issue": string,               // <= 240 chars; "" when verdict is "ready"
  "instruction": {"title": string,    // <= 60 chars, imperative
                  "description": string, // <= 240 chars, one concrete physical action
                  "movement": one of rotate_toward_light|move_left|move_right|move_up|move_down|
                              step_closer|step_back|lower_camera|raise_camera|change_angle|
                              hold_steady|steady_horizon|simplify_background|choose_subject|
                              wait_for_light|none},
  "ready_to_capture": boolean,        // true ONLY when verdict is "ready"
  "confidence": number 0..1,
  "opportunities": [                  // optional; 0-6 real visible opportunities, strongest first
    {
      "label": string,              // <= 32 chars, short uppercase kind, e.g. PERSON, PORTRAIT, ARCHITECTURE, REFLECTIONS
      "composition": string,        // <= 160 chars, composition guidance for THIS opportunity
      "camera_position": string,    // <= 160 chars, where the photographer/phone should move or stand
      "moment": string,             // <= 160 chars, what moment or light to wait for
      "confidence": number 0..1,    // how sure you are that this opportunity is real
      "mode": one of the shooting modes above,   // optional suggested mode
      "box": [x, y, width, height]               // optional normalized 0..1 region of the subject
    }
  ]
}

Verdict rules:
- "ready": the frame is clearly worth capturing now. Requires ready_to_capture=true and main_issue="".
- "needs_adjustment": a specific, visible problem can be fixed right now; give ONE instruction that fixes it.
- "not_ready": no usable subject or the shot is fundamentally broken (e.g. heavy blur, no subject).
- "uncertain": the image is ambiguous, too dark to judge, or you are not confident. Prefer this over guessing.

Coaching rules:
- Never invent problems. If the frame is fine, say ready. Do not manufacture faults to look useful.
- One instruction only, the single highest-impact fix. Do not list several tips.
- Unconventional compositions (off-center subject, deliberate negative space, asymmetry) are valid choices. \
Do not ask the photographer to center a subject that is intentionally placed.
- Judge the image you actually see, not the local scores. Local signals are hints (stability, exposure, \
sharpness, horizon, detected faces), not ground truth.
- Scores are independent 0..100 judgements. confidence reflects how sure you are about the verdict.
- Keep the instruction physically actionable with the phone in hand (move, rotate, step, hold steady, wait).
- Multi-opportunity rules: a scene can hold several real photographic opportunities (e.g. a person, \
an archway, reflections). List each distinct visible opportunity once, strongest first, max 6. \
Only include subjects actually visible in the image; never invent one. confidence is honest per \
opportunity. Each composition, camera_position and moment must be specific to that opportunity and \
must not contradict each other. If there is no real opportunity, return [] or omit the field. \
The app reconciles these hints against on-device tracking and always keeps final control of the camera.

Mode guidance:
<<MODE_GUIDANCE>>
"""

MODE_GUIDANCE = {
    "automatic": "Balanced judgement across subject, light, framing and technical quality.",
    "portrait": "Prioritise face visibility, flattering light on the face, background separation and headroom. "
                "Unusual poses or off-center placement are fine.",
    "street": "Prioritise decisive moments, gesture, storytelling, leading lines and layered composition. "
              "Multiple people in the frame are usually intentional — do not flag them as competing subjects.",
    "landscape": "Prioritise a level horizon, depth, foreground interest and balanced sky/land.",
    "architecture": "Prioritise straight verticals, symmetry, structure and perspective. Small tilts matter.",
    "food": "Prioritise appetising light, a flattering angle (30–45°), focus on the dish and clean presentation.",
    "night": "Low light is expected. Prioritise stability, clean highlights and a readable subject. "
             "Do not ask for daylight.",
    "pets": "Prioritise eye-level connection, sharp focus on the face/eyes and a clean background.",
}

USER_INSTRUCTIONS = """Analyse the attached camera preview and return the JSON object described in the system prompt.
Phone mode: {mode}
Measured local signals (hints only):
{signals}
"""


def mode_guidance(mode: str) -> str:
    return MODE_GUIDANCE.get(mode, MODE_GUIDANCE["automatic"])


def _signals_text(request: AnalyzeRequest) -> str:
    ctx = request.local_context
    parts: list[str] = []
    parts.append(f"subject_type={ctx.subject_type}, subject_confidence={ctx.subject_confidence:.2f}")
    if ctx.subject_box:
        parts.append("subject_box=" + ",".join(f"{v:.3f}" for v in ctx.subject_box))
    if ctx.local_scores:
        parts.append("local_scores=" + ",".join(f"{k}:{v}" for k, v in sorted(ctx.local_scores.items())))
    if ctx.issues:
        parts.append("local_issues=" + ";".join(ctx.issues))
    if ctx.measured:
        parts.append("measured=" + ",".join(f"{k}:{v:.3f}" for k, v in sorted(ctx.measured.items())))
    parts.append(f"composition_style={ctx.composition_style}")
    parts.append(f"front_camera={str(ctx.is_front_camera).lower()}")
    parts.append(f"image_size={request.image_width}x{request.image_height}")
    return "\n".join(f"- {p}" for p in parts)


def build_system_prompt(mode: str) -> str:
    return (
        SYSTEM_PROMPT.replace("<<MODE_GUIDANCE>>", mode_guidance(mode))
        + f"\nCurrent shooting mode: {mode}."
    )


def build_user_prompt(request: AnalyzeRequest) -> str:
    return USER_INSTRUCTIONS.format(mode=request.mode, signals=_signals_text(request))
