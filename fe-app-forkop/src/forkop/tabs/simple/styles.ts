// language=CSS
export const styles = `
.fkp-simple-page {
    max-width: 720px;
    margin: 0 auto;
}

/* Themes lay cbi-value rows out for their own widgets; these rows hold plain text too. */
.fkp-simple .cbi-value.fkp-simple__row {
    display: grid;
    grid-template-columns: minmax(120px, 200px) minmax(0, 1fr);
    grid-template-areas: none;
    grid-template-rows: auto;
    align-items: center;
    gap: 6px 16px;
}

.fkp-simple .cbi-value.fkp-simple__row > .cbi-value-title,
.fkp-simple .cbi-value.fkp-simple__row > .cbi-value-field {
    display: block;
    grid-row: 1;
    width: auto;
    max-width: none;
    margin: 0;
    padding: 0;
    text-align: left;
    justify-self: start;
}

/* The label on the left, its control on the right. */
.fkp-simple .cbi-value.fkp-simple__row > .cbi-value-field {
    justify-self: end;
    text-align: right;
}


.fkp-simple .cbi-value.fkp-simple__row > .cbi-value-title {
    grid-column: 1;
}

.fkp-simple .cbi-value.fkp-simple__row > .cbi-value-field {
    grid-column: 2;
}

.fkp-simple__action-row {
    padding: 18px 0;
    text-align: center;
}

.fkp-simple .cbi-button.fkp-simple__action {
    min-width: 16em;
    padding: 0.8em 2.4em;
    border-radius: 999px;
    font-size: 1.3em;
    font-weight: 600;
    line-height: 1.2;
    height: auto;
}

.fkp-simple .cbi-button.fkp-simple__action[disabled] {
    opacity: 0.6;
    cursor: wait;
}

.fkp-simple__status .cbi-value-field {
    color: var(--text-color-medium, inherit);
}

.fkp-simple__advanced {
    padding-top: 14px;
    text-align: center;
    font-size: 0.9em;
}

.fkp-simple__advanced a,
.fkp-simple__account a {
    color: color-mix(in srgb, currentColor 60%, transparent);
}

.fkp-simple__telegram {
    margin: 1em 0;
    text-align: center;
}

.fkp-simple__key {
    box-sizing: border-box;
    width: 100%;
    margin-bottom: 8px;
}

.fkp-simple__modal-status {
    margin-top: 1em;
}
`;
