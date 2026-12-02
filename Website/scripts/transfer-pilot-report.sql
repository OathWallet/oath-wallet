-- Read-only page aggregates for the December 2 transfer-guidance release.
-- First full UTC day: December 3. End bounds are exclusive.
-- No session identifiers or raw visitor records leave this query.
-- Store clicks are outbound actions. This cannot measure installations,
-- cross-host journeys, Google queries, indexing or helpful support resolutions.
with periods(label, starts_at, ends_at) as (
  values
    ('days 1-28', timestamptz '2026-12-03 00:00:00+00', timestamptz '2026-12-31 00:00:00+00'),
    ('days 29-56', timestamptz '2026-12-31 00:00:00+00', timestamptz '2027-01-28 00:00:00+00'),
    ('days 57-84', timestamptz '2027-01-28 00:00:00+00', timestamptz '2027-02-25 00:00:00+00')
), cohort(path, role) as (
  values
    ('/help/articles/find-missing-transfer','new hub'),
    ('/help/articles/xrp-exchange-deposit-missing-tag','new detailed guide'),
    ('/help/articles/solana-token-account-owner','new detailed guide'),
    ('/articles/withdraw-bitcoin-cash-kraken-to-oath','new detailed guide'),
    ('/networks/bitcoin-cash','existing owner'),
    ('/networks/tron','existing owner'),
    ('/networks/polkadot','existing owner'),
    ('/networks/fantom','existing owner'),
    ('/help/articles/send-troubleshooting','existing owner'),
    ('/help/articles/send-tags-and-memos','existing owner'),
    ('/help/articles/solana-address-path','existing owner'),
    ('/networks/aptos','comparison'),
    ('/networks/solana','comparison'),
    ('/networks/sui','comparison'),
    ('/networks/stellar','comparison')
), views as (
  select p.label, e.path, count(*) as page_views, count(distinct e.session_id) as sessions
  from periods p join public.website_events e
    on e.occurred_at >= p.starts_at and e.occurred_at < p.ends_at
  join cohort c on c.path=e.path
  where e.kind='page_view'
  group by p.label,e.path
), actions as (
  select p.label, e.path, count(*) as store_clicks, count(distinct e.session_id) as clicking_sessions
  from periods p join public.website_events e
    on e.occurred_at >= p.starts_at and e.occurred_at < p.ends_at
  join cohort c on c.path=e.path
  where e.kind='download'
  group by p.label,e.path
)
select p.label, c.path, c.role,
       case when now()<p.starts_at then 'not started'
            when now()<p.ends_at then 'partial' else 'complete' end as period_status,
       case when now()>=p.starts_at then coalesce(v.page_views,0) end as page_views,
       case when now()>=p.starts_at then coalesce(v.sessions,0) end as sessions,
       case when now()>=p.starts_at then coalesce(a.store_clicks,0) end as outbound_store_clicks,
       case when now()>=p.starts_at then coalesce(a.clicking_sessions,0) end as clicking_sessions
from periods p cross join cohort c
left join views v on v.label=p.label and v.path=c.path
left join actions a on a.label=p.label and a.path=c.path
order by p.starts_at,c.role,c.path;
