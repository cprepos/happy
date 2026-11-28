// addons: our relay voice's wire types, kept beside upstream's voice.ts (left
// as upstream has it) so merges do not conflict there. index.ts exports this
// file with one marked line; it also carries the voice stream protocol.

import * as z from 'zod';
import {
    VoiceConversationDeniedSchema,
    VoiceConversationGrantedSchema,
} from './voice';

export * from './voiceStream';

/**
 * How a client reaches voice on a server.
 * - `stream`: audio over the `/v1/voice/stream` WebSocket; the server handles LiveKit.
 * - `elevenlabs`: the client joins ElevenLabs with a grant from `POST /v1/voice/conversations`.
 */
export const VoiceBackendSchema = z.enum(['stream', 'elevenlabs']);

export type VoiceBackend = z.infer<typeof VoiceBackendSchema>;

/**
 * Response of `GET /v1/voice/config`: the backends this server offers, and the
 * one clients use unless the user chose another. A server offering none answers
 * `{ backends: [], defaultBackend: null }`.
 */
export const VoiceConfigResponseSchema = z.object({
    backends: z.array(VoiceBackendSchema),
    defaultBackend: VoiceBackendSchema.nullable(),
});

export type VoiceConfigResponse = z.infer<typeof VoiceConfigResponseSchema>;

/**
 * Request body of `POST /v1/voice/conversations`. With `agentId` the request is
 * for an ElevenLabs grant; without it, for a LiveKit grant.
 */
export const VoiceConversationRequestSchema = z.object({
    sessionId: z.string().optional(),
    language: z.string().optional(),
    agentId: z.string().optional(),
});

export type VoiceConversationRequest = z.infer<typeof VoiceConversationRequestSchema>;

/**
 * Voice is allowed: join LiveKit room `roomName` at `url` with `token`.
 * The token dispatches the `happy-voice` agent worker into the room.
 */
export const VoiceConversationLiveKitGrantSchema = z.object({
    allowed: z.literal(true),
    conversationId: z.string(),
    roomName: z.string(),
    token: z.string(),
    url: z.string(),
});

/**
 * Voice is allowed: start ElevenLabs agent `agentId` with `conversationToken`.
 * Upstream's grant (`VoiceConversationGrantedSchema`), by the name we use for it.
 */
export const VoiceConversationElevenLabsGrantSchema = VoiceConversationGrantedSchema;

// Both grants have `allowed: true`, so these are plain unions: a discriminated
// union needs a different `allowed` value for each option.
export const VoiceConversationAnyGrantedSchema = z.union([
    VoiceConversationLiveKitGrantSchema,
    VoiceConversationElevenLabsGrantSchema,
]);

/** What `POST /v1/voice/conversations` answers on our server: either grant, or a refusal. */
export const VoiceConversationAnyResponseSchema = z.union([
    VoiceConversationLiveKitGrantSchema,
    VoiceConversationElevenLabsGrantSchema,
    VoiceConversationDeniedSchema,
]);

export type VoiceConversationLiveKitGrant = z.infer<typeof VoiceConversationLiveKitGrantSchema>;
export type VoiceConversationElevenLabsGrant = z.infer<typeof VoiceConversationElevenLabsGrantSchema>;
export type VoiceConversationDenied = z.infer<typeof VoiceConversationDeniedSchema>;
export type VoiceConversationAnyGranted = z.infer<typeof VoiceConversationAnyGrantedSchema>;
export type VoiceConversationAnyResponse = z.infer<typeof VoiceConversationAnyResponseSchema>;

/** Limit value meaning "no limit" in `VoiceUsageResponse`. */
export const VOICE_UNLIMITED = Number.MAX_SAFE_INTEGER;
