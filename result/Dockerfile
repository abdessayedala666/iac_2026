FROM node:18-slim

WORKDIR /usr/local/app

RUN npm install -g nodemon

COPY package*.json ./
RUN npm ci && \
    npm cache clean --force && \
    mv /usr/local/app/node_modules /node_modules

COPY . .

ENV PORT=4000
EXPOSE 4000

CMD ["node", "server.js"]
