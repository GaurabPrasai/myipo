export type IssueType =
  | 'IPO'
  | 'FPO'
  | 'RIGHT'
  | 'MUTUAL_FUND'
  | 'DEBENTURE'
  | 'AUCTION';

export type IssueStatus = 'open' | 'upcoming' | 'closed' | 'result_out';

export interface NormalizedIssue {
  id: string;
  companyName: string;
  symbol: string;
  type: IssueType;
  status: IssueStatus;
  openDate: string; // YYYY-MM-DD
  closeDate: string; // YYYY-MM-DD
  sharePrice: number;
  minShares: number;
  resultAvailable: boolean;
  /** CDSC result ids merged into this issue, so alerts survive an id change. */
  cdscResultIds?: string[];
  issueManager?: string;
  subscriptionRatio?: number;
}

export type CalendarEventType =
  | 'holiday'
  | 'ipo_open'
  | 'ipo_close'
  | 'book_close'
  | 'agm'
  | 'lock_in'
  | 'other';

export interface CalendarEvent {
  id: string;
  title: string;
  date: string; // YYYY-MM-DD
  type: CalendarEventType;
  symbol?: string;
  issueId?: string;
  description?: string;
}

export interface IssuesResponse {
  updatedAt: string;
  issues: NormalizedIssue[];
}

export interface CalendarResponse {
  updatedAt: string;
  events: CalendarEvent[];
}

export interface LtpResponse {
  updatedAt: string;
  prices: Record<string, number>;
}

export type PushTopic = 'ipo_open' | 'ipo_closing' | 'ipo_result';

export interface PushNotification {
  topic: PushTopic;
  title: string;
  body: string;
  data: {
    type: PushTopic;
    issueId: string;
    symbol: string;
  };
}

export interface FirebaseServiceAccount {
  project_id: string;
  client_email: string;
  private_key: string;
  token_uri?: string;
}

export interface Env {
  MYIPO_KV: KVNamespace;
  FIREBASE_SERVICE_ACCOUNT_JSON?: string;
  ADMIN_TRIGGER_TOKEN?: string;
  CDSC_RESULTS_URL?: string;
  ISSUES_UPSTREAM_URL?: string;
  CALENDAR_UPSTREAM_URL?: string;
  LTP_UPSTREAM_URL?: string;
}
