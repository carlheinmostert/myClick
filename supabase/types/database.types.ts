// Generated from the live myClick Supabase schema (project wmfunnzchykqkkeuqmev)
// via the Supabase `generate_typescript_types` API after Slice 2 (2a).
// REGENERATE after any schema change: `supabase gen types typescript`
// (or the MCP generate_typescript_types tool). Do not hand-edit.
//
// Note: the iOS client is Swift; these TypeScript types are for the
// edge-function layer (auth in 2c, the streaming relay later).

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
      [_ in never]: never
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
