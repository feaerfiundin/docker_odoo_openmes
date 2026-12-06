FROM ${ODOO_BASE_IMAGE}
USER root
COPY requirements.txt /tmp/stack-requirements.txt
RUN if [ -s /tmp/stack-requirements.txt ]; then \
        python3 -m pip install --no-cache-dir --break-system-packages -r /tmp/stack-requirements.txt; \
    fi
USER odoo
