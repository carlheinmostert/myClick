// Generated from the live myClick Supabase schema (staging branch gjwsgizrruxhviuffhqj)
// via the Supabase `generate_typescript_types` API, regenerated after the
// group-key vault escrow migration (0054, ADR-0019 Option B, #495).
// REGENERATE after any schema change: `supabase gen types typescript`
// (or the MCP generate_typescript_types tool). Do not hand-edit.
//
export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

export type Database = {
  // Allows to automatically instantiate createClient with right options
  // instead of createClient<Database, { PostgrestVersion: 'XX' }>(URL, KEY)
  __InternalSupabase: {
    PostgrestVersion: "14.5"
  }
  public: {
    Tables: {
      account: {
        Row: {
          auth_provider: Database["public"]["Enums"]["auth_provider"]
          auth_ref: string
          closed_at: string | null
          created_at: string
          display_name_ciphertext: string | null
          id: string
          identity_public_key: string | null
          licence_state: string | null
        }
        Insert: {
          auth_provider?: Database["public"]["Enums"]["auth_provider"]
          auth_ref: string
          closed_at?: string | null
          created_at?: string
          display_name_ciphertext?: string | null
          id: string
          identity_public_key?: string | null
          licence_state?: string | null
        }
        Update: {
          auth_provider?: Database["public"]["Enums"]["auth_provider"]
          auth_ref?: string
          closed_at?: string | null
          created_at?: string
          display_name_ciphertext?: string | null
          id?: string
          identity_public_key?: string | null
          licence_state?: string | null
        }
        Relationships: []
      }
      audit_log: {
        Row: {
          action: string
          actor_id: string | null
          click_id: string | null
          created_at: string
          detail: Json
          id: string
          target_id: string | null
          target_kind: string | null
        }
        Insert: {
          action: string
          actor_id?: string | null
          click_id?: string | null
          created_at?: string
          detail?: Json
          id?: string
          target_id?: string | null
          target_kind?: string | null
        }
        Update: {
          action?: string
          actor_id?: string | null
          click_id?: string | null
          created_at?: string
          detail?: Json
          id?: string
          target_id?: string | null
          target_kind?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "audit_log_actor_id_fkey"
            columns: ["actor_id"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "audit_log_click_id_fkey"
            columns: ["click_id"]
            isOneToOne: false
            referencedRelation: "click"
            referencedColumns: ["id"]
          },
        ]
      }
      click: {
        Row: {
          archived_at: string | null
          category: Database["public"]["Enums"]["click_category"]
          created_at: string
          id: string
          name: string
          name_ciphertext: string | null
          needs_rotation: boolean
          stream_ttl_days: number
          streaming_enabled: boolean
        }
        Insert: {
          archived_at?: string | null
          category: Database["public"]["Enums"]["click_category"]
          created_at?: string
          id?: string
          name: string
          name_ciphertext?: string | null
          needs_rotation?: boolean
          stream_ttl_days?: number
          streaming_enabled?: boolean
        }
        Update: {
          archived_at?: string | null
          category?: Database["public"]["Enums"]["click_category"]
          created_at?: string
          id?: string
          name?: string
          name_ciphertext?: string | null
          needs_rotation?: boolean
          stream_ttl_days?: number
          streaming_enabled?: boolean
        }
        Relationships: []
      }
      click_distribution_epoch: {
        Row: {
          click_id: string
          epoch: number
        }
        Insert: {
          click_id: string
          epoch?: number
        }
        Update: {
          click_id?: string
          epoch?: number
        }
        Relationships: [
          {
            foreignKeyName: "click_distribution_epoch_click_id_fkey"
            columns: ["click_id"]
            isOneToOne: true
            referencedRelation: "click"
            referencedColumns: ["id"]
          },
        ]
      }
      content_key_wrap: {
        Row: {
          created_at: string
          group_key_version_id: string | null
          id: string
          person_id: string
          wrapped_content_key: string
          wrapped_under: Database["public"]["Enums"]["wrapped_under"]
        }
        Insert: {
          created_at?: string
          group_key_version_id?: string | null
          id?: string
          person_id: string
          wrapped_content_key: string
          wrapped_under: Database["public"]["Enums"]["wrapped_under"]
        }
        Update: {
          created_at?: string
          group_key_version_id?: string | null
          id?: string
          person_id?: string
          wrapped_content_key?: string
          wrapped_under?: Database["public"]["Enums"]["wrapped_under"]
        }
        Relationships: [
          {
            foreignKeyName: "content_key_wrap_group_key_version_id_fkey"
            columns: ["group_key_version_id"]
            isOneToOne: false
            referencedRelation: "group_key_version"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "content_key_wrap_person_id_fkey"
            columns: ["person_id"]
            isOneToOne: false
            referencedRelation: "person"
            referencedColumns: ["id"]
          },
        ]
      }
      distribution_revocation: {
        Row: {
          click_id: string
          created_at: string
          id: string
          person_id: string
          revoked_epoch: number
        }
        Insert: {
          click_id: string
          created_at?: string
          id?: string
          person_id: string
          revoked_epoch: number
        }
        Update: {
          click_id?: string
          created_at?: string
          id?: string
          person_id?: string
          revoked_epoch?: number
        }
        Relationships: [
          {
            foreignKeyName: "distribution_revocation_click_id_fkey"
            columns: ["click_id"]
            isOneToOne: false
            referencedRelation: "click"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "distribution_revocation_person_id_fkey"
            columns: ["person_id"]
            isOneToOne: false
            referencedRelation: "person"
            referencedColumns: ["id"]
          },
        ]
      }
      embedding: {
        Row: {
          ciphertext: string
          created_at: string
          id: string
          model_version: string
          person_id: string
          template_index: number
        }
        Insert: {
          ciphertext: string
          created_at?: string
          id?: string
          model_version: string
          person_id: string
          template_index: number
        }
        Update: {
          ciphertext?: string
          created_at?: string
          id?: string
          model_version?: string
          person_id?: string
          template_index?: number
        }
        Relationships: [
          {
            foreignKeyName: "embedding_person_id_fkey"
            columns: ["person_id"]
            isOneToOne: false
            referencedRelation: "person"
            referencedColumns: ["id"]
          },
        ]
      }
      event_exclusion: {
        Row: {
          created_at: string
          id: string
          person_id: string
          premises_id: string
        }
        Insert: {
          created_at?: string
          id?: string
          person_id: string
          premises_id: string
        }
        Update: {
          created_at?: string
          id?: string
          person_id?: string
          premises_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "event_exclusion_person_id_fkey"
            columns: ["person_id"]
            isOneToOne: false
            referencedRelation: "person"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "event_exclusion_premises_id_fkey"
            columns: ["premises_id"]
            isOneToOne: false
            referencedRelation: "premises"
            referencedColumns: ["id"]
          },
        ]
      }
      group_key_vault_wrap: {
        Row: {
          account_id: string
          created_at: string
          group_key_version_id: string
          wrapped_group_key: string
        }
        Insert: {
          account_id: string
          created_at?: string
          group_key_version_id: string
          wrapped_group_key: string
        }
        Update: {
          account_id?: string
          created_at?: string
          group_key_version_id?: string
          wrapped_group_key?: string
        }
        Relationships: [
          {
            foreignKeyName: "group_key_vault_wrap_account_id_fkey"
            columns: ["account_id"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "group_key_vault_wrap_group_key_version_id_fkey"
            columns: ["group_key_version_id"]
            isOneToOne: false
            referencedRelation: "group_key_version"
            referencedColumns: ["id"]
          },
        ]
      }
      group_key_version: {
        Row: {
          click_id: string
          created_at: string
          id: string
          version: number
        }
        Insert: {
          click_id: string
          created_at?: string
          id?: string
          version: number
        }
        Update: {
          click_id?: string
          created_at?: string
          id?: string
          version?: number
        }
        Relationships: [
          {
            foreignKeyName: "group_key_version_click_id_fkey"
            columns: ["click_id"]
            isOneToOne: false
            referencedRelation: "click"
            referencedColumns: ["id"]
          },
        ]
      }
      group_key_wrap: {
        Row: {
          account_id: string
          created_at: string
          group_key_version_id: string
          id: string
          wrapped_group_key: string
        }
        Insert: {
          account_id: string
          created_at?: string
          group_key_version_id: string
          id?: string
          wrapped_group_key: string
        }
        Update: {
          account_id?: string
          created_at?: string
          group_key_version_id?: string
          id?: string
          wrapped_group_key?: string
        }
        Relationships: [
          {
            foreignKeyName: "group_key_wrap_account_id_fkey"
            columns: ["account_id"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "group_key_wrap_group_key_version_id_fkey"
            columns: ["group_key_version_id"]
            isOneToOne: false
            referencedRelation: "group_key_version"
            referencedColumns: ["id"]
          },
        ]
      }
      guardian_proposal: {
        Row: {
          created_at: string
          id: string
          person_id: string
          proposed_account_id: string
          proposed_by: string
          resolved_at: string | null
          state: Database["public"]["Enums"]["guardian_proposal_state"]
        }
        Insert: {
          created_at?: string
          id?: string
          person_id: string
          proposed_account_id: string
          proposed_by: string
          resolved_at?: string | null
          state?: Database["public"]["Enums"]["guardian_proposal_state"]
        }
        Update: {
          created_at?: string
          id?: string
          person_id?: string
          proposed_account_id?: string
          proposed_by?: string
          resolved_at?: string | null
          state?: Database["public"]["Enums"]["guardian_proposal_state"]
        }
        Relationships: [
          {
            foreignKeyName: "guardian_proposal_person_id_fkey"
            columns: ["person_id"]
            isOneToOne: false
            referencedRelation: "person"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "guardian_proposal_proposed_account_id_fkey"
            columns: ["proposed_account_id"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "guardian_proposal_proposed_by_fkey"
            columns: ["proposed_by"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
        ]
      }
      guardianship: {
        Row: {
          account_id: string
          created_at: string
          id: string
          person_id: string
          role: Database["public"]["Enums"]["guardianship_role"]
        }
        Insert: {
          account_id: string
          created_at?: string
          id?: string
          person_id: string
          role: Database["public"]["Enums"]["guardianship_role"]
        }
        Update: {
          account_id?: string
          created_at?: string
          id?: string
          person_id?: string
          role?: Database["public"]["Enums"]["guardianship_role"]
        }
        Relationships: [
          {
            foreignKeyName: "guardianship_account_id_fkey"
            columns: ["account_id"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "guardianship_person_id_fkey"
            columns: ["person_id"]
            isOneToOne: false
            referencedRelation: "person"
            referencedColumns: ["id"]
          },
        ]
      }
      guardianship_request: {
        Row: {
          click_id: string
          created_at: string
          id: string
          person_id: string
          requester_account_id: string
          resolved_at: string | null
          resolved_by: string | null
          state: Database["public"]["Enums"]["guardianship_request_state"]
        }
        Insert: {
          click_id: string
          created_at?: string
          id?: string
          person_id: string
          requester_account_id: string
          resolved_at?: string | null
          resolved_by?: string | null
          state?: Database["public"]["Enums"]["guardianship_request_state"]
        }
        Update: {
          click_id?: string
          created_at?: string
          id?: string
          person_id?: string
          requester_account_id?: string
          resolved_at?: string | null
          resolved_by?: string | null
          state?: Database["public"]["Enums"]["guardianship_request_state"]
        }
        Relationships: [
          {
            foreignKeyName: "guardianship_request_click_id_fkey"
            columns: ["click_id"]
            isOneToOne: false
            referencedRelation: "click"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "guardianship_request_person_id_fkey"
            columns: ["person_id"]
            isOneToOne: false
            referencedRelation: "person"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "guardianship_request_requester_account_id_fkey"
            columns: ["requester_account_id"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "guardianship_request_resolved_by_fkey"
            columns: ["resolved_by"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
        ]
      }
      invite: {
        Row: {
          click_id: string
          created_at: string
          created_by: string
          expiry: string
          id: string
          inviter_name_ciphertext: string | null
          max_uses: number | null
          revoked_at: string | null
          used_count: number
        }
        Insert: {
          click_id: string
          created_at?: string
          created_by: string
          expiry: string
          id?: string
          inviter_name_ciphertext?: string | null
          max_uses?: number | null
          revoked_at?: string | null
          used_count?: number
        }
        Update: {
          click_id?: string
          created_at?: string
          created_by?: string
          expiry?: string
          id?: string
          inviter_name_ciphertext?: string | null
          max_uses?: number | null
          revoked_at?: string | null
          used_count?: number
        }
        Relationships: [
          {
            foreignKeyName: "invite_click_id_fkey"
            columns: ["click_id"]
            isOneToOne: false
            referencedRelation: "click"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "invite_created_by_fkey"
            columns: ["created_by"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
        ]
      }
      licence: {
        Row: {
          assignee_id: string | null
          created_at: string
          id: string
          kind: Database["public"]["Enums"]["licence_kind"]
          owner_id: string
          subscription_id: string | null
        }
        Insert: {
          assignee_id?: string | null
          created_at?: string
          id?: string
          kind: Database["public"]["Enums"]["licence_kind"]
          owner_id: string
          subscription_id?: string | null
        }
        Update: {
          assignee_id?: string | null
          created_at?: string
          id?: string
          kind?: Database["public"]["Enums"]["licence_kind"]
          owner_id?: string
          subscription_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "licence_assignee_id_fkey"
            columns: ["assignee_id"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "licence_owner_id_fkey"
            columns: ["owner_id"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "licence_subscription_id_fkey"
            columns: ["subscription_id"]
            isOneToOne: false
            referencedRelation: "subscription"
            referencedColumns: ["id"]
          },
        ]
      }
      membership: {
        Row: {
          account_id: string
          can_capture: boolean
          click_id: string
          created_at: string
          id: string
          is_admin: boolean
          member_name_ciphertext: string | null
          member_name_version: number | null
          pending_name_ciphertext: string | null
          receive_scope: Database["public"]["Enums"]["receive_scope"]
          state: Database["public"]["Enums"]["membership_state"]
        }
        Insert: {
          account_id: string
          can_capture?: boolean
          click_id: string
          created_at?: string
          id?: string
          is_admin?: boolean
          member_name_ciphertext?: string | null
          member_name_version?: number | null
          pending_name_ciphertext?: string | null
          receive_scope?: Database["public"]["Enums"]["receive_scope"]
          state?: Database["public"]["Enums"]["membership_state"]
        }
        Update: {
          account_id?: string
          can_capture?: boolean
          click_id?: string
          created_at?: string
          id?: string
          is_admin?: boolean
          member_name_ciphertext?: string | null
          member_name_version?: number | null
          pending_name_ciphertext?: string | null
          receive_scope?: Database["public"]["Enums"]["receive_scope"]
          state?: Database["public"]["Enums"]["membership_state"]
        }
        Relationships: [
          {
            foreignKeyName: "membership_account_id_fkey"
            columns: ["account_id"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "membership_click_id_fkey"
            columns: ["click_id"]
            isOneToOne: false
            referencedRelation: "click"
            referencedColumns: ["id"]
          },
        ]
      }
      optin: {
        Row: {
          click_id: string
          consent_ref: string | null
          created_at: string
          distribute: boolean
          id: string
          opted_in_at: string
          person_id: string
          state: Database["public"]["Enums"]["optin_state"]
        }
        Insert: {
          click_id: string
          consent_ref?: string | null
          created_at?: string
          distribute?: boolean
          id?: string
          opted_in_at?: string
          person_id: string
          state?: Database["public"]["Enums"]["optin_state"]
        }
        Update: {
          click_id?: string
          consent_ref?: string | null
          created_at?: string
          distribute?: boolean
          id?: string
          opted_in_at?: string
          person_id?: string
          state?: Database["public"]["Enums"]["optin_state"]
        }
        Relationships: [
          {
            foreignKeyName: "optin_click_id_fkey"
            columns: ["click_id"]
            isOneToOne: false
            referencedRelation: "click"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "optin_person_id_fkey"
            columns: ["person_id"]
            isOneToOne: false
            referencedRelation: "person"
            referencedColumns: ["id"]
          },
        ]
      }
      person: {
        Row: {
          age_band: Database["public"]["Enums"]["age_band"]
          age_band_ciphertext: string | null
          created_at: string
          display_name: string
          display_name_ciphertext: string | null
          id: string
          is_self: boolean
        }
        Insert: {
          age_band?: Database["public"]["Enums"]["age_band"]
          age_band_ciphertext?: string | null
          created_at?: string
          display_name: string
          display_name_ciphertext?: string | null
          id?: string
          is_self?: boolean
        }
        Update: {
          age_band?: Database["public"]["Enums"]["age_band"]
          age_band_ciphertext?: string | null
          created_at?: string
          display_name?: string
          display_name_ciphertext?: string | null
          id?: string
          is_self?: boolean
        }
        Relationships: []
      }
      premises: {
        Row: {
          click_id: string
          created_at: string
          end_at: string | null
          id: string
          kind: Database["public"]["Enums"]["premises_kind"]
          label: string
          polygon: Json
          start_at: string | null
        }
        Insert: {
          click_id: string
          created_at?: string
          end_at?: string | null
          id?: string
          kind: Database["public"]["Enums"]["premises_kind"]
          label: string
          polygon: Json
          start_at?: string | null
        }
        Update: {
          click_id?: string
          created_at?: string
          end_at?: string | null
          id?: string
          kind?: Database["public"]["Enums"]["premises_kind"]
          label?: string
          polygon?: Json
          start_at?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "premises_click_id_fkey"
            columns: ["click_id"]
            isOneToOne: false
            referencedRelation: "click"
            referencedColumns: ["id"]
          },
        ]
      }
      stream_blob: {
        Row: {
          click_id: string
          consent_epoch: number
          expires_at: string
          face_regions_ciphertext: string
          group_key_version_id: string
          id: string
          publish_batch_id: string | null
          shredded_at: string | null
          state: Database["public"]["Enums"]["stream_blob_state"]
          storage_path: string
          uploaded_at: string
          uploaded_by: string
          version: number
          wrapped_blob_key: string | null
        }
        Insert: {
          click_id: string
          consent_epoch: number
          expires_at: string
          face_regions_ciphertext: string
          group_key_version_id: string
          id?: string
          publish_batch_id?: string | null
          shredded_at?: string | null
          state?: Database["public"]["Enums"]["stream_blob_state"]
          storage_path: string
          uploaded_at?: string
          uploaded_by: string
          version?: number
          wrapped_blob_key?: string | null
        }
        Update: {
          click_id?: string
          consent_epoch?: number
          expires_at?: string
          face_regions_ciphertext?: string
          group_key_version_id?: string
          id?: string
          publish_batch_id?: string | null
          shredded_at?: string | null
          state?: Database["public"]["Enums"]["stream_blob_state"]
          storage_path?: string
          uploaded_at?: string
          uploaded_by?: string
          version?: number
          wrapped_blob_key?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "stream_blob_click_id_fkey"
            columns: ["click_id"]
            isOneToOne: false
            referencedRelation: "click"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "stream_blob_group_key_version_id_fkey"
            columns: ["group_key_version_id"]
            isOneToOne: false
            referencedRelation: "group_key_version"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "stream_blob_uploaded_by_fkey"
            columns: ["uploaded_by"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
        ]
      }
      stream_blob_subject: {
        Row: {
          blob_id: string
          id: string
          person_id: string
        }
        Insert: {
          blob_id: string
          id?: string
          person_id: string
        }
        Update: {
          blob_id?: string
          id?: string
          person_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "stream_blob_subject_blob_id_fkey"
            columns: ["blob_id"]
            isOneToOne: false
            referencedRelation: "stream_blob"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "stream_blob_subject_person_id_fkey"
            columns: ["person_id"]
            isOneToOne: false
            referencedRelation: "person"
            referencedColumns: ["id"]
          },
        ]
      }
      stream_entitlement: {
        Row: {
          account_id: string
          source:
            | Database["public"]["Enums"]["stream_entitlement_source"]
            | null
          sponsoring_click_id: string | null
          status: Database["public"]["Enums"]["stream_entitlement_status"]
          subscription_id: string | null
          trial_expires_at: string | null
          trial_started_at: string | null
          updated_at: string
        }
        Insert: {
          account_id: string
          source?:
            | Database["public"]["Enums"]["stream_entitlement_source"]
            | null
          sponsoring_click_id?: string | null
          status?: Database["public"]["Enums"]["stream_entitlement_status"]
          subscription_id?: string | null
          trial_expires_at?: string | null
          trial_started_at?: string | null
          updated_at?: string
        }
        Update: {
          account_id?: string
          source?:
            | Database["public"]["Enums"]["stream_entitlement_source"]
            | null
          sponsoring_click_id?: string | null
          status?: Database["public"]["Enums"]["stream_entitlement_status"]
          subscription_id?: string | null
          trial_expires_at?: string | null
          trial_started_at?: string | null
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "stream_entitlement_account_id_fkey"
            columns: ["account_id"]
            isOneToOne: true
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "stream_entitlement_sponsoring_click_id_fkey"
            columns: ["sponsoring_click_id"]
            isOneToOne: false
            referencedRelation: "click"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "stream_entitlement_subscription_id_fkey"
            columns: ["subscription_id"]
            isOneToOne: false
            referencedRelation: "subscription"
            referencedColumns: ["id"]
          },
        ]
      }
      subscription: {
        Row: {
          created_at: string
          external_ref: string
          id: string
          owner_id: string
          paid_seat_count: number
          provider: Database["public"]["Enums"]["subscription_provider"]
          renews_at: string | null
          tier: string | null
          trial_ends_at: string | null
        }
        Insert: {
          created_at?: string
          external_ref: string
          id?: string
          owner_id: string
          paid_seat_count?: number
          provider: Database["public"]["Enums"]["subscription_provider"]
          renews_at?: string | null
          tier?: string | null
          trial_ends_at?: string | null
        }
        Update: {
          created_at?: string
          external_ref?: string
          id?: string
          owner_id?: string
          paid_seat_count?: number
          provider?: Database["public"]["Enums"]["subscription_provider"]
          renews_at?: string | null
          tier?: string | null
          trial_ends_at?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "subscription_owner_id_fkey"
            columns: ["owner_id"]
            isOneToOne: false
            referencedRelation: "account"
            referencedColumns: ["id"]
          },
        ]
      }
      webauthn_account_state: {
        Row: {
          account_id: string
          first_registered_at: string
        }
        Insert: {
          account_id: string
          first_registered_at?: string
        }
        Update: {
          account_id?: string
          first_registered_at?: string
        }
        Relationships: []
      }
      webauthn_challenge: {
        Row: {
          account_id: string | null
          challenge: string
          created_at: string
          expires_at: string
          id: string
          kind: string
        }
        Insert: {
          account_id?: string | null
          challenge: string
          created_at?: string
          expires_at: string
          id?: string
          kind: string
        }
        Update: {
          account_id?: string | null
          challenge?: string
          created_at?: string
          expires_at?: string
          id?: string
          kind?: string
        }
        Relationships: []
      }
      webauthn_credential: {
        Row: {
          aaguid: string | null
          account_id: string
          created_at: string
          credential_id: string
          id: string
          label: string | null
          last_used_at: string | null
          public_key: string
          sign_count: number
          transports: string[] | null
        }
        Insert: {
          aaguid?: string | null
          account_id: string
          created_at?: string
          credential_id: string
          id?: string
          label?: string | null
          last_used_at?: string | null
          public_key: string
          sign_count?: number
          transports?: string[] | null
        }
        Update: {
          aaguid?: string | null
          account_id?: string
          created_at?: string
          credential_id?: string
          id?: string
          label?: string | null
          last_used_at?: string | null
          public_key?: string
          sign_count?: number
          transports?: string[] | null
        }
        Relationships: []
      }
      webauthn_recovery: {
        Row: {
          account_id: string
          armed_at: string
          cancel_token: string
          canceled_at: string | null
          expires_at: string
          id: string
        }
        Insert: {
          account_id: string
          armed_at?: string
          cancel_token: string
          canceled_at?: string | null
          expires_at: string
          id?: string
        }
        Update: {
          account_id?: string
          armed_at?: string
          cancel_token?: string
          canceled_at?: string | null
          expires_at?: string
          id?: string
        }
        Relationships: []
      }
    }
    Views: {
      [_ in never]: never
    }
    Functions: {
      _advance_click_epoch: { Args: { p_click_id: string }; Returns: number }
      _audit_append: {
        Args: {
          p_action: string
          p_click_id: string
          p_detail?: Json
          p_target_id?: string
          p_target_kind?: string
        }
        Returns: undefined
      }
      _install_blob_reseals: {
        Args: {
          p_blob_reseals: Json
          p_click_id: string
          p_new_group_key_version_id: string
        }
        Returns: number
      }
      _licence_applies_to_click: {
        Args: { p_account_id: string; p_click_id: string }
        Returns: boolean
      }
      _shred_blob_object: { Args: { p_blob_id: string }; Returns: undefined }
      _stream_blob_deliverable_to: {
        Args: { p_account_id: string; p_blob_id: string }
        Returns: boolean
      }
      _stream_entitlement_admits: {
        Args: { p_account_id: string }
        Returns: boolean
      }
      _ttl_shred_expired_blobs: { Args: never; Returns: number }
      accept_capture: { Args: { p_click_id: string }; Returns: undefined }
      accept_guardian: { Args: { p_person_id: string }; Returns: undefined }
      accept_guardianship_request: {
        Args: { p_request_id: string }
        Returns: undefined
      }
      accept_licence: { Args: { p_licence_id: string }; Returns: undefined }
      add_event_premises: {
        Args: {
          p_click_id: string
          p_end_at: string
          p_label: string
          p_notify_copy?: string
          p_polygon: Json
          p_start_at: string
        }
        Returns: string
      }
      add_premises: {
        Args: { p_click_id: string; p_label: string; p_polygon: Json }
        Returns: string
      }
      admin_remove_person: {
        Args: { p_click_id: string; p_person_id: string }
        Returns: undefined
      }
      admin_retract_stream_blob: {
        Args: { p_blob_id: string; p_expected_version: number }
        Returns: undefined
      }
      admit_member: {
        Args: { p_account_id: string; p_click_id: string }
        Returns: undefined
      }
      approve_optin: { Args: { p_optin_id: string }; Returns: undefined }
      archive_click: { Args: { p_click_id: string }; Returns: undefined }
      assign_licence: {
        Args: { p_assignee_account_id: string; p_licence_id: string }
        Returns: undefined
      }
      authorize_stream_upload: {
        Args: { p_click_id: string }
        Returns: boolean
      }
      bulk_approve: { Args: { p_optin_ids: string[] }; Returns: number }
      bulk_reject: {
        Args: { p_optin_ids: string[]; p_reason?: string }
        Returns: number
      }
      close_account: { Args: never; Returns: undefined }
      create_account: {
        Args: { p_auth_ref: string; p_identity_pubkey?: string }
        Returns: string
      }
      create_click: {
        Args: {
          p_category: Database["public"]["Enums"]["click_category"]
          p_name_ciphertext: string
        }
        Returns: string
      }
      create_invite: {
        Args: {
          p_click_id: string
          p_expiry?: string
          p_inviter_name_ciphertext?: string
        }
        Returns: string
      }
      create_person: {
        Args: {
          p_age_band_ciphertext?: string
          p_display_name_ciphertext: string
          p_id: string
          p_is_self?: boolean
        }
        Returns: string
      }
      current_account_id: { Args: never; Returns: string }
      decline_guardianship_request: {
        Args: { p_request_id: string }
        Returns: undefined
      }
      delete_click: { Args: { p_click_id: string }; Returns: undefined }
      delete_premises: { Args: { p_premises_id: string }; Returns: undefined }
      distribute_group_key: {
        Args: { p_click_id: string; p_member_wraps: Json; p_version: number }
        Returns: string
      }
      enrol_person: {
        Args: {
          p_age_band_ciphertext: string
          p_click_id: string
          p_display_name_ciphertext: string
          p_embeddings: Json
          p_group_key_version_id: string
          p_group_wrapped_content_key: string
          p_is_self: boolean
          p_model_version: string
          p_person_id: string
          p_vault_wrapped_content_key: string
        }
        Returns: string
      }
      event_exclude_person: {
        Args: { p_person_id: string; p_premises_id: string }
        Returns: undefined
      }
      export_my_data: { Args: never; Returns: Json }
      extend_event: {
        Args: { p_new_end_at: string; p_premises_id: string }
        Returns: undefined
      }
      fetch_account_pubkey: { Args: { p_account_id: string }; Returns: string }
      fetch_audit_log: {
        Args: { p_click_id: string; p_filters?: Json }
        Returns: {
          action: string
          actor_id: string
          created_at: string
          detail: Json
          id: string
          target_id: string
          target_kind: string
        }[]
      }
      fetch_for_reblur: {
        Args: { p_blob_id: string }
        Returns: {
          blob_id: string
          click_id: string
          consent_epoch: number
          expires_at: string
          face_regions_ciphertext_b64: string
          group_key_version_id: string
          storage_path: string
          version: number
          wrapped_blob_key_b64: string
        }[]
      }
      fetch_my_group_key_vault_wraps: {
        Args: { p_click_id: string }
        Returns: {
          group_key_version_id: string
          version: number
          wrapped_group_key: string
        }[]
      }
      fetch_my_group_key_wraps: {
        Args: { p_click_id: string }
        Returns: {
          group_key_version_id: string
          version: number
          wrapped_group_key: string
        }[]
      }
      fetch_my_person_vault_wrap: {
        Args: { p_person_id: string }
        Returns: string
      }
      fetch_my_persons: {
        Args: never
        Returns: {
          age_band_ciphertext: string
          age_band_legacy: Database["public"]["Enums"]["age_band"]
          age_band_needs_backfill: boolean
          display_name_ciphertext: string
          is_self: boolean
          name_needs_backfill: boolean
          person_id: string
        }[]
      }
      fetch_roster_ciphertext: {
        Args: { p_click_id: string }
        Returns: {
          embedding_ciphertext: string
          group_key_version_id: string
          model_version: string
          person_id: string
          template_index: number
          wrapped_content_key: string
        }[]
      }
      fetch_rotation_reseal_blobs: {
        Args: {
          p_after?: string
          p_click_id: string
          p_limit?: number
          p_old_group_key_version_id: string
        }
        Returns: {
          blob_id: string
          face_regions_ciphertext_b64: string
          group_key_version_id: string
          version: number
          wrapped_blob_key_b64: string
        }[]
      }
      fetch_rotation_reseal_inputs: {
        Args: { p_click_id: string }
        Returns: {
          account_id: string
          click_name_ciphertext: string
          identity_public_key: string
          member_name_ciphertext: string
          member_name_version: number
        }[]
      }
      fetch_stream_blob_ciphertext: {
        Args: { p_blob_id: string }
        Returns: {
          blob_id: string
          click_id: string
          expires_at: string
          group_key_version_id: string
          storage_path: string
          wrapped_blob_key_b64: string
        }[]
      }
      get_pending_approvals: {
        Args: { p_click_id: string }
        Returns: {
          consent_ref: string
          display_name_ciphertext: string
          group_key_version_id: string
          name_needs_backfill: boolean
          opted_in_at: string
          optin_id: string
          outlier_flag: boolean
          person_id: string
          wrapped_content_key: string
        }[]
      }
      handover_person: {
        Args: { p_new_account_id: string; p_person_id: string }
        Returns: undefined
      }
      install_rotation_blob_reseals: {
        Args: {
          p_blob_reseals: Json
          p_click_id: string
          p_new_group_key_version_id: string
        }
        Returns: number
      }
      is_admin: { Args: { p_click_id: string }; Returns: boolean }
      is_assignee: { Args: { p_licence_id: string }; Returns: boolean }
      is_guardian: { Args: { p_person_id: string }; Returns: boolean }
      is_licence_owner: { Args: { p_licence_id: string }; Returns: boolean }
      is_member: { Args: { p_click_id: string }; Returns: boolean }
      is_self: { Args: { p_account_id: string }; Returns: boolean }
      join_click: { Args: { p_invite_token: string }; Returns: string }
      leave_click: { Args: { p_click_id: string }; Returns: undefined }
      list_click_members: {
        Args: { p_click_id: string }
        Returns: {
          account_id: string
          can_capture: boolean
          is_admin: boolean
          member_name_ciphertext: string
          member_name_version: number
          receive_scope: Database["public"]["Enums"]["receive_scope"]
        }[]
      }
      list_click_recognised_people: {
        Args: { p_click_id: string }
        Returns: {
          display_name_ciphertext: string
          distribute: boolean
          group_key_version_id: string
          name_needs_backfill: boolean
          opted_in_at: string
          person_id: string
          wrapped_content_key: string
        }[]
      }
      list_guardianship_requests_for_me: {
        Args: never
        Returns: {
          click_id: string
          created_at: string
          person_id: string
          request_id: string
          requester_account_id: string
        }[]
      }
      list_my_clicks: {
        Args: never
        Returns: {
          can_capture: boolean
          category: Database["public"]["Enums"]["click_category"]
          click_id: string
          is_admin: boolean
          member_count: number
          name_ciphertext: string
          name_needs_backfill: boolean
          name_plaintext_for_backfill: string
          state: Database["public"]["Enums"]["membership_state"]
          stream_ttl_days: number
          streaming_enabled: boolean
        }[]
      }
      list_my_people_click_exposure: {
        Args: never
        Returns: {
          click_category: Database["public"]["Enums"]["click_category"]
          click_id: string
          click_name_ciphertext: string
          click_name_needs_backfill: boolean
          click_name_placeholder: string
          i_admin: boolean
          name_needs_backfill: boolean
          optin_state: Database["public"]["Enums"]["optin_state"]
          person_id: string
          person_name_ciphertext: string
        }[]
      }
      list_my_premises: {
        Args: never
        Returns: {
          click_id: string
          end_at: string
          id: string
          kind: Database["public"]["Enums"]["premises_kind"]
          label: string
          polygon: Json
          start_at: string
        }[]
      }
      list_my_published_stream: {
        Args: { p_click_id: string }
        Returns: {
          blobs: Json
        }[]
      }
      list_pending_members: {
        Args: { p_click_id: string }
        Returns: {
          account_id: string
          joined_at: string
          pending_name_ciphertext: string
        }[]
      }
      list_stream: {
        Args: { p_click_id: string }
        Returns: {
          blobs: Json
          deliverable_count: number
          entitled: boolean
        }[]
      }
      my_actionable_counts: {
        Args: never
        Returns: {
          click_id: string
          pending_admits: number
          pending_approvals: number
        }[]
      }
      opt_in_person: {
        Args: {
          p_click_id: string
          p_consent_ref?: string
          p_person_id: string
        }
        Returns: string
      }
      opt_out_person: {
        Args: { p_click_id: string; p_person_id: string }
        Returns: undefined
      }
      peek_invite: {
        Args: { p_invite_token: string }
        Returns: {
          click_category: Database["public"]["Enums"]["click_category"]
          click_id: string
          click_name_placeholder: string
          inviter_identity_pubkey: string
          inviter_name_ciphertext: string
          member_count: number
        }[]
      }
      propose_capture: {
        Args: {
          p_account_id: string
          p_click_id: string
          p_licence_offer?: string
        }
        Returns: undefined
      }
      propose_guardian: {
        Args: { p_person_id: string; p_proposed_account_id: string }
        Returns: undefined
      }
      publish_identity_key: { Args: { p_pubkey: string }; Returns: undefined }
      publish_stream_blob: {
        Args: {
          p_click_id: string
          p_expected_group_key_version_id: string
          p_face_regions_ciphertext_b64: string
          p_publish_batch_id: string
          p_storage_path: string
          p_subject_person_ids: string[]
          p_wrapped_blob_key_b64: string
        }
        Returns: string
      }
      put_content_key_wraps: {
        Args: { p_person_id: string; p_wraps: Json }
        Returns: number
      }
      put_group_key_vault_wrap: {
        Args: { p_group_key_version_id: string; p_wrapped_group_key: string }
        Returns: undefined
      }
      reenroll_person: { Args: { p_person_id: string }; Returns: undefined }
      reject_optin: {
        Args: { p_optin_id: string; p_reason?: string }
        Returns: undefined
      }
      remove_member: {
        Args: { p_account_id: string; p_click_id: string }
        Returns: undefined
      }
      republish_stream_blob: {
        Args: {
          p_expected_version: number
          p_face_regions_ciphertext_b64: string
          p_old_blob_id: string
          p_storage_path: string
          p_subject_person_ids: string[]
          p_wrapped_blob_key_b64: string
        }
        Returns: string
      }
      request_guardianship: {
        Args: { p_click_id: string; p_person_id: string }
        Returns: string
      }
      retract_stream_blob: {
        Args: { p_blob_id: string; p_expected_version: number }
        Returns: undefined
      }
      revoke_guardian_proposal: {
        Args: { p_person_id: string; p_proposed_account_id: string }
        Returns: undefined
      }
      revoke_invite: { Args: { p_invite_token: string }; Returns: undefined }
      revoke_licence: { Args: { p_licence_id: string }; Returns: undefined }
      rotate_group_key: {
        Args: {
          p_blob_reseals?: Json
          p_click_id: string
          p_expected_version: number
          p_member_wraps: Json
          p_name_reseals?: Json
          p_new_version: number
          p_removed_account_id?: string
          p_rewrapped_content_keys?: Json
        }
        Returns: string
      }
      set_admin: {
        Args: { p_account_id: string; p_click_id: string; p_is_admin: boolean }
        Returns: undefined
      }
      set_biometric_pause: {
        Args: { p_person_id: string; p_reason?: string }
        Returns: undefined
      }
      set_distribution: {
        Args: { p_click_id: string; p_distribute: boolean; p_person_id: string }
        Returns: undefined
      }
      set_member_name: {
        Args: { p_click_id: string; p_name_ciphertext_b64: string }
        Returns: undefined
      }
      set_my_display_name: {
        Args: { p_name_ciphertext_b64: string }
        Returns: undefined
      }
      set_pending_name: {
        Args: { p_invite_token: string; p_name_ciphertext_b64: string }
        Returns: undefined
      }
      set_premises_window: {
        Args: {
          p_ends_at?: string
          p_premises_id: string
          p_starts_at?: string
        }
        Returns: undefined
      }
      set_receive_scope: {
        Args: {
          p_click_id: string
          p_scope: Database["public"]["Enums"]["receive_scope"]
        }
        Returns: undefined
      }
      set_stream_ttl_days: {
        Args: { p_click_id: string; p_days: number }
        Returns: undefined
      }
      set_streaming_enabled: {
        Args: { p_click_id: string; p_enabled: boolean }
        Returns: undefined
      }
      store_embedding: {
        Args: {
          p_ciphertext: string
          p_model_version: string
          p_person_id: string
          p_template_index: number
        }
        Returns: string
      }
      sync_stream_subscription: {
        Args: {
          p_external_ref: string
          p_provider: Database["public"]["Enums"]["subscription_provider"]
          p_renews_at: string
          p_tier: string
          p_trial_ends_at: string
        }
        Returns: undefined
      }
      sync_subscription: {
        Args: {
          p_external_ref: string
          p_provider: Database["public"]["Enums"]["subscription_provider"]
          p_renews_at?: string
          p_seats: number
          p_tier?: string
          p_trial_ends_at?: string
        }
        Returns: string
      }
      transfer_licence: {
        Args: { p_licence_id: string; p_new_assignee: string }
        Returns: undefined
      }
      update_click: {
        Args: {
          p_category?: Database["public"]["Enums"]["click_category"]
          p_click_id: string
          p_name_ciphertext?: string
        }
        Returns: undefined
      }
      update_event_window: {
        Args: { p_ends_at: string; p_event_id: string; p_starts_at: string }
        Returns: undefined
      }
      update_person: {
        Args: {
          p_age_band_ciphertext?: string
          p_display_name_ciphertext?: string
          p_person_id: string
        }
        Returns: undefined
      }
      update_premises: {
        Args: { p_label?: string; p_polygon?: Json; p_premises_id: string }
        Returns: undefined
      }
      withdraw_distribution: {
        Args: { p_click_id: string; p_person_id: string }
        Returns: number
      }
    }
    Enums: {
      age_band: "unknown" | "infant" | "child" | "teen" | "adult"
      auth_provider: "email"
      click_category: "family" | "school" | "peer"
      guardian_proposal_state: "pending" | "accepted" | "revoked"
      guardianship_request_state: "pending" | "accepted" | "declined"
      guardianship_role: "primary" | "co"
      licence_kind: "free_personal" | "paid"
      membership_state: "pending" | "active" | "left" | "removed"
      optin_state: "pending" | "approved" | "rejected" | "opted_out"
      premises_kind: "permanent" | "event"
      receive_scope: "off" | "mine" | "all"
      stream_blob_state: "live" | "superseded" | "shredded"
      stream_entitlement_source:
        | "own_subscription"
        | "family_shared"
        | "trial"
        | "school_sponsored"
      stream_entitlement_status: "active" | "trial" | "lapsed" | "none"
      subscription_provider: "apple_iap" | "web" | "invoice"
      wrapped_under: "vault_key" | "group_key"
    }
    CompositeTypes: {
      [_ in never]: never
    }
  }
}

type DatabaseWithoutInternals = Omit<Database, "__InternalSupabase">

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] &
        DefaultSchema["Views"])
    ? (DefaultSchema["Tables"] &
        DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
        Row: infer R
      }
      ? R
      : never
    : never

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Insert: infer I
    }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Insert: infer I
      }
      ? I
      : never
    : never

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Update: infer U
    }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Update: infer U
      }
      ? U
      : never
    : never

export type Enums<
  DefaultSchemaEnumNameOrOptions extends
    | keyof DefaultSchema["Enums"]
    | { schema: keyof DatabaseWithoutInternals },
  EnumName extends DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never = never,
> = DefaultSchemaEnumNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
    ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
    : never

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never = never,
> = PublicCompositeTypeNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
    ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
    : never

export const Constants = {
  public: {
    Enums: {
      age_band: ["unknown", "infant", "child", "teen", "adult"],
      auth_provider: ["email"],
      click_category: ["family", "school", "peer"],
      guardian_proposal_state: ["pending", "accepted", "revoked"],
      guardianship_request_state: ["pending", "accepted", "declined"],
      guardianship_role: ["primary", "co"],
      licence_kind: ["free_personal", "paid"],
      membership_state: ["pending", "active", "left", "removed"],
      optin_state: ["pending", "approved", "rejected", "opted_out"],
      premises_kind: ["permanent", "event"],
      receive_scope: ["off", "mine", "all"],
      stream_blob_state: ["live", "superseded", "shredded"],
      stream_entitlement_source: [
        "own_subscription",
        "family_shared",
        "trial",
        "school_sponsored",
      ],
      stream_entitlement_status: ["active", "trial", "lapsed", "none"],
      subscription_provider: ["apple_iap", "web", "invoice"],
      wrapped_under: ["vault_key", "group_key"],
    },
  },
} as const
