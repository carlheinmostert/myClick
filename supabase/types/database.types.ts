// Generated from the live myClick Supabase schema (staging branch gjwsgizrruxhviuffhqj)
// via the Supabase `generate_typescript_types` API after Slice 2 (2b — RPC surface).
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
          id: string
          identity_public_key: string | null
          licence_state: string | null
        }
        Insert: {
          auth_provider?: Database["public"]["Enums"]["auth_provider"]
          auth_ref: string
          closed_at?: string | null
          created_at?: string
          id?: string
          identity_public_key?: string | null
          licence_state?: string | null
        }
        Update: {
          auth_provider?: Database["public"]["Enums"]["auth_provider"]
          auth_ref?: string
          closed_at?: string | null
          created_at?: string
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
        }
        Insert: {
          archived_at?: string | null
          category: Database["public"]["Enums"]["click_category"]
          created_at?: string
          id?: string
          name: string
        }
        Update: {
          archived_at?: string | null
          category?: Database["public"]["Enums"]["click_category"]
          created_at?: string
          id?: string
          name?: string
        }
        Relationships: []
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
          state: Database["public"]["Enums"]["membership_state"]
        }
        Insert: {
          account_id: string
          can_capture?: boolean
          click_id: string
          created_at?: string
          id?: string
          is_admin?: boolean
          state?: Database["public"]["Enums"]["membership_state"]
        }
        Update: {
          account_id?: string
          can_capture?: boolean
          click_id?: string
          created_at?: string
          id?: string
          is_admin?: boolean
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
          id: string
          opted_in_at: string
          person_id: string
          state: Database["public"]["Enums"]["optin_state"]
        }
        Insert: {
          click_id: string
          consent_ref?: string | null
          created_at?: string
          id?: string
          opted_in_at?: string
          person_id: string
          state?: Database["public"]["Enums"]["optin_state"]
        }
        Update: {
          click_id?: string
          consent_ref?: string | null
          created_at?: string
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
          created_at: string
          display_name: string
          id: string
          is_self: boolean
        }
        Insert: {
          age_band?: Database["public"]["Enums"]["age_band"]
          created_at?: string
          display_name: string
          id?: string
          is_self?: boolean
        }
        Update: {
          age_band?: Database["public"]["Enums"]["age_band"]
          created_at?: string
          display_name?: string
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
    }
    Views: {
      [_ in never]: never
    }
    Functions: {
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
      _licence_applies_to_click: {
        Args: { p_account_id: string; p_click_id: string }
        Returns: boolean
      }
      accept_capture: { Args: { p_click_id: string }; Returns: undefined }
      accept_guardian: { Args: { p_person_id: string }; Returns: undefined }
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
      approve_optin: { Args: { p_optin_id: string }; Returns: undefined }
      archive_click: { Args: { p_click_id: string }; Returns: undefined }
      assign_licence: {
        Args: { p_assignee_account_id: string; p_licence_id: string }
        Returns: undefined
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
          p_name: string
        }
        Returns: string
      }
      create_invite: {
        Args: { p_click_id: string; p_expiry?: string }
        Returns: string
      }
      create_person: {
        Args: {
          p_age_band?: Database["public"]["Enums"]["age_band"]
          p_display_name: string
          p_is_self?: boolean
        }
        Returns: string
      }
      current_account_id: { Args: never; Returns: string }
      delete_click: { Args: { p_click_id: string }; Returns: undefined }
      delete_premises: { Args: { p_premises_id: string }; Returns: undefined }
      distribute_group_key: {
        Args: { p_click_id: string; p_member_wraps: Json; p_version: number }
        Returns: string
      }
      event_exclude_person: {
        Args: { p_person_id: string; p_premises_id: string }
        Returns: undefined
      }
      export_click_consent_csv: {
        Args: { p_click_id: string }
        Returns: string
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
      fetch_my_group_key_wraps: {
        Args: { p_click_id: string }
        Returns: {
          group_key_version_id: string
          version: number
          wrapped_group_key: string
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
      get_pending_approvals: {
        Args: { p_click_id: string }
        Returns: {
          consent_ref: string
          display_name: string
          opted_in_at: string
          optin_id: string
          outlier_flag: boolean
          person_id: string
        }[]
      }
      handover_person: {
        Args: { p_new_account_id: string; p_person_id: string }
        Returns: undefined
      }
      is_admin: { Args: { p_click_id: string }; Returns: boolean }
      is_assignee: { Args: { p_licence_id: string }; Returns: boolean }
      is_guardian: { Args: { p_person_id: string }; Returns: boolean }
      is_licence_owner: { Args: { p_licence_id: string }; Returns: boolean }
      is_member: { Args: { p_click_id: string }; Returns: boolean }
      is_self: { Args: { p_account_id: string }; Returns: boolean }
      join_click: { Args: { p_invite_token: string }; Returns: string }
      leave_click: { Args: { p_click_id: string }; Returns: undefined }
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
      propose_capture: {
        Args: {
          p_account_id: string
          p_click_id: string
          p_licence_offer?: string
        }
        Returns: undefined
      }
      propose_guardian: {
        Args: { p_account_id: string; p_person_id: string }
        Returns: undefined
      }
      publish_identity_key: { Args: { p_pubkey: string }; Returns: undefined }
      put_content_key_wraps: {
        Args: { p_person_id: string; p_wraps: Json }
        Returns: number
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
      revoke_licence: { Args: { p_licence_id: string }; Returns: undefined }
      rotate_group_key: {
        Args: {
          p_click_id: string
          p_expected_version: number
          p_member_wraps: Json
          p_new_version: number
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
      store_embedding: {
        Args: {
          p_ciphertext: string
          p_model_version: string
          p_person_id: string
          p_template_index: number
        }
        Returns: string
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
          p_name?: string
        }
        Returns: undefined
      }
      update_person: {
        Args: {
          p_age_band?: Database["public"]["Enums"]["age_band"]
          p_display_name?: string
          p_person_id: string
        }
        Returns: undefined
      }
      update_premises: {
        Args: { p_label?: string; p_polygon?: Json; p_premises_id: string }
        Returns: undefined
      }
    }
    Enums: {
      age_band: "unknown" | "infant" | "child" | "teen" | "adult"
      auth_provider: "email"
      click_category: "family" | "school" | "peer"
      guardianship_role: "primary" | "co"
      licence_kind: "free_personal" | "paid"
      membership_state: "pending" | "active" | "left" | "removed"
      optin_state: "pending" | "approved" | "rejected" | "opted_out"
      premises_kind: "permanent" | "event"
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
      guardianship_role: ["primary", "co"],
      licence_kind: ["free_personal", "paid"],
      membership_state: ["pending", "active", "left", "removed"],
      optin_state: ["pending", "approved", "rejected", "opted_out"],
      premises_kind: ["permanent", "event"],
      subscription_provider: ["apple_iap", "web", "invoice"],
      wrapped_under: ["vault_key", "group_key"],
    },
  },
} as const
