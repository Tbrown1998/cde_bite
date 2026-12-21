"""dbt_utils stand-ins so sqlfluff can render the models without dbt."""


def generate_surrogate_key(field_list):
    return (
        "md5(" + " || '-' || ".join(f"coalesce(cast({f} as varchar), '')" for f in field_list) + ")"
    )


def date_spine(datepart, start_date, end_date):
    return (
        f"select dateadd({datepart}, seq4(), {start_date}) as date_{datepart} "
        f"from table(generator(rowcount => 1000))"
    )
