FROM node:22-alpine
WORKDIR /app
COPY --chown=node:node *.mjs ./
ENV NODE_ENV=production PORT=8787 RELAY_HOST=0.0.0.0
USER node
EXPOSE 8787
HEALTHCHECK --interval=20s --timeout=4s --start-period=3s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:8787/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]
CMD ["node", "server.mjs"]
