-- Each restaurant has exactly one version marked current, and it's the one that runs
-- to the end of time. Facts that join "the restaurant today" rely on this.
select
    restaurant_id,
    count_if(is_current) as current_versions,
    count_if(valid_to = {{ end_of_time() }}) as open_ended_versions
from {{ ref('dim_restaurants') }}
where restaurant_key != {{ unknown_key() }}
group by restaurant_id
having count_if(is_current) != 1 or count_if(valid_to = {{ end_of_time() }}) != 1
