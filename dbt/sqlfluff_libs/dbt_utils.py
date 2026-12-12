"""Stand-ins for the dbt_utils macros my models call, so sqlfluff can lint them.

sqlfluff renders Jinja without dbt, so package macros don't exist there. These return
SQL of the same shape (not the same text) as the real macros; dbt itself always uses
the real package.
"""


def generate_surrogate_key(field_list):
    return (
        "md5(" + " || '-' || ".join(f"coalesce(cast({f} as varchar), '')" for f in field_list) + ")"
    )


def date_spine(datepart, start_date, end_date):
    return (
        f"select dateadd({datepart}, seq4(), {start_date}) as date_{datepart} "
        f"from table(generator(rowcount => 1000))"
    )
